import CWSULZFSE
import CWSUZlib
import Foundation
import ShimSupport

// `NSData`'s compression, which Windows Foundation lacks. As on a Mac, the
// result holds the algorithm's stream alone, with no length before it.

extension NSData {
    /// The algorithms `compressed(using:)` offers.
    public enum CompressionAlgorithm: Int, Sendable {
        /// Apple's own, by its reference implementation (`CWSULZFSE`).
        case lzfse
        case lz4
        case lzma
        /// Raw DEFLATE at level 5 (RFC 1951): no zlib header or checksum.
        case zlib
    }

    /// The data compressed. Throws `NSCompressionFailedError` when it cannot be.
    public func compressed(using algorithm: CompressionAlgorithm) throws -> NSData {
        let source = Data(referencing: self)
        switch algorithm {
        case .lzfse: return NSData(data: try LZFSE.encode(source))
        case .zlib: return NSData(data: try Deflate.encode(source))
        case .lz4: unimplemented("NSData.compressed(using: .lz4)")
        case .lzma: unimplemented("NSData.compressed(using: .lzma)")
        }
    }

    /// The data `compressed(using:)` made this from. Throws
    /// `NSDecompressionFailedError` when this is not a whole stream of the algorithm.
    public func decompressed(using algorithm: CompressionAlgorithm) throws -> NSData {
        let source = Data(referencing: self)
        switch algorithm {
        case .lzfse: return NSData(data: try LZFSE.decode(source))
        case .zlib: return NSData(data: try Deflate.decode(source))
        case .lz4: unimplemented("NSData.decompressed(using: .lz4)")
        case .lzma: unimplemented("NSData.decompressed(using: .lzma)")
        }
    }
}

extension NSMutableData {
    /// Compresses the data in place.
    public func compress(using algorithm: CompressionAlgorithm) throws {
        setData(Data(referencing: try compressed(using: algorithm)))
    }

    /// Decompresses the data in place.
    public func decompress(using algorithm: CompressionAlgorithm) throws {
        setData(Data(referencing: try decompressed(using: algorithm)))
    }
}

extension CocoaError.Code {
    /// Data could not be compressed.
    public static var compressionFailed: CocoaError.Code { .init(rawValue: 5376) }
    /// Data could not be decompressed.
    public static var decompressionFailed: CocoaError.Code { .init(rawValue: 5377) }
}

private enum LZFSE {
    static func encode(_ source: Data) throws -> Data {
        // What does not shrink is stored in blocks with a header each, so a
        // little more than the source is always enough.
        var capacity = source.count + source.count / 8 + 4_096
        while true {
            if let result = run(source, capacity: capacity, lzfse_encode_buffer), !result.isEmpty { return result }
            guard capacity < source.count * 2 + 65_536 else { throw CocoaError(.compressionFailed) }
            capacity = source.count * 2 + 65_536
        }
    }

    static func decode(_ source: Data) throws -> Data {
        // The library returns 0 for a damaged stream, and for one that
        // decodes to nothing: the end marker, alone or after the stored block
        // of no bytes that the library writes for no data.
        let end = Data("bvx$".utf8), emptyBlock = Data("bvx-".utf8) + Data(count: 4)
        if source == end || source == emptyBlock + end { return Data() }
        guard source.count > end.count else { throw CocoaError(.decompressionFailed) }
        var capacity = max(65_536, source.count * 4)
        while true {
            guard let result = run(source, capacity: capacity, lzfse_decode_buffer) else { throw CocoaError(.decompressionFailed) }
            guard !result.isEmpty else { throw CocoaError(.decompressionFailed) }
            // A full buffer may hold only the beginning.
            if result.count < capacity { return result }
            guard capacity <= Int.max / 4 else { throw CocoaError(.decompressionFailed) }
            capacity *= 4
        }
    }

    private typealias Coder = (UnsafeMutablePointer<UInt8>?, Int, UnsafePointer<UInt8>?, Int, UnsafeMutableRawPointer?) -> Int

    /// What `coder` writes for `source` into a buffer of `capacity` bytes;
    /// nil when there is no memory for one.
    private static func run(_ source: Data, capacity: Int, _ coder: Coder) -> Data? {
        guard let memory = malloc(capacity) else { return nil }
        // An empty buffer has no address, which the coders are not made for.
        var nothing: UInt8 = 0
        let count = source.withUnsafeBytes { bytes in
            withUnsafePointer(to: &nothing) { empty in
                coder(memory.assumingMemoryBound(to: UInt8.self), capacity,
                      bytes.bindMemory(to: UInt8.self).baseAddress ?? empty, bytes.count, nil)
            }
        }
        guard count > 0, let shrunk = realloc(memory, count) else {
            free(memory)
            return count > 0 ? nil : Data()
        }
        return Data(bytesNoCopy: shrunk, count: count, deallocator: .free)
    }
}

private enum Deflate {
    static func encode(_ source: Data) throws -> Data {
        var stream = z_stream()
        guard deflateInit2_(&stream, 5, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION,
                            Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw CocoaError(.compressionFailed) }
        defer { deflateEnd(&stream) }
        return try run(source, &stream, failure: .compressionFailed) { deflate($0, $1) }
    }

    static func decode(_ source: Data) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw CocoaError(.decompressionFailed)
        }
        defer { inflateEnd(&stream) }
        return try run(source, &stream, failure: .decompressionFailed) { inflate($0, $1) }
    }

    /// Feeds `source` through `step` in pieces that fit zlib's 32-bit counts.
    private static func run(_ source: Data, _ stream: inout z_stream, failure: CocoaError.Code,
                            _ step: (UnsafeMutablePointer<z_stream>, Int32) -> Int32) throws -> Data {
        var result = Data()
        var piece = [UInt8](repeating: 0, count: 262_144)
        try source.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var offset = 0
            var status = Z_OK
            repeat {
                if stream.avail_in == 0, offset < bytes.count {
                    let count = min(bytes.count - offset, 1 << 30)
                    stream.next_in = UnsafeMutablePointer(mutating: bytes.baseAddress!.advanced(by: offset)
                        .assumingMemoryBound(to: UInt8.self))
                    stream.avail_in = UInt32(count)
                    offset += count
                }
                let written = piece.withUnsafeMutableBufferPointer { buffer -> Int in
                    stream.next_out = buffer.baseAddress
                    stream.avail_out = UInt32(buffer.count)
                    status = step(&stream, offset == bytes.count ? Z_FINISH : Z_NO_FLUSH)
                    return buffer.count - Int(stream.avail_out)
                }
                result.append(contentsOf: piece[..<written])
                // Z_BUF_ERROR says no progress was possible: the stream has no end.
                guard status == Z_OK || status == Z_STREAM_END || (status == Z_BUF_ERROR && written > 0) else {
                    throw CocoaError(failure)
                }
            } while status != Z_STREAM_END
        }
        return result
    }
}
