import Foundation

/// An image of the headless platform. It decodes nothing:
///
/// - Made from pixels, it keeps them (as BGRA, converting RGBA input) and
///   encodes them as an uncompressed PNG.
/// - Made from encoded data, it keeps the data and reads the pixel size from
///   the header of a PNG, GIF, BMP or JPEG (other formats report a zero
///   size); its size in points is that divided by the scale it was made
///   with. It has no pixels, and encoding it as its own type returns the
///   data it was made from.
/// - Symbols, file icons and canvas snapshots are named placeholders of the
///   requested size, with no pixels and no encoding.
/// - Symbols start as templates; every other image starts as not one.
@MainActor
public final class HeadlessImage: PlatformImage {
    public enum Source: Equatable, Sendable {
        case pixels(PixelFormat)
        /// A uniform type identifier, such as "public.png".
        case encoded(type: String)
        case symbol(name: String, weight: Int)
        case fileIcon(path: String)
        /// The icon of a program, by `PlatformApplication.identifier`.
        case applicationIcon(identifier: String)
        /// The icon of a kind of file, by its extension with the dot, or of a folder.
        case typeIcon(fileExtension: String, isDirectory: Bool)
        case canvasSnapshot(commandCount: Int)
        /// `renderImage` of an element of the kind ("container", "control.button").
        case elementRender(kind: String)
    }

    // What the image is made of never changes, and is read on any thread.
    public nonisolated let source: Source
    /// In points.
    public nonisolated let size: CGSize
    /// Pixels per point.
    public nonisolated let scale: Double
    public nonisolated let pixels: PlatformBitmap?
    /// The data an encoded image was made from.
    public nonisolated let encodedData: Data?
    public var isTemplate: Bool

    init(source: Source, size: CGSize, scale: Double = 1, pixels: PlatformBitmap? = nil, encodedData: Data? = nil) {
        self.source = source
        self.size = size
        self.scale = scale
        self.pixels = pixels
        self.encodedData = encodedData
        if case .symbol = source {
            isTemplate = true
        } else {
            isTemplate = false
        }
    }

    public nonisolated func encoded(as type: String, quality: Double) -> Data? {
        switch source {
        case .encoded(let ownType):
            return ownType == type ? encodedData : nil
        case .pixels:
            guard type == "public.png", let pixels else { return nil }
            return HeadlessImageCoding.png(from: pixels)
        default:
            return nil
        }
    }

    /// A short description, for `describe()`.
    public var summary: String {
        let size = HeadlessGeometry.format(self.size)
        let kind: String
        switch source {
        case .pixels: kind = "pixels"
        case .encoded(let type): kind = "encoded(\(type))"
        case .symbol(let name, _): kind = "symbol(\(name))"
        case .fileIcon(let path): kind = "file-icon(\(path))"
        case .applicationIcon(let identifier): kind = "application-icon(\(identifier))"
        case .typeIcon(let fileExtension, let isDirectory): kind = isDirectory ? "folder-icon" : "type-icon(\(fileExtension))"
        case .canvasSnapshot: kind = "snapshot"
        case .elementRender(let elementKind): kind = "render(\(elementKind))"
        }
        return kind + size + (isTemplate ? " template" : "")
    }
}

/// Reading image headers and writing PNG files, without decoding anything.
enum HeadlessImageCoding {
    static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    /// The type of encoded image data and its size in pixels, or nil when
    /// the data is no image format the platform decodes.
    static func identify(_ data: Data) -> (type: String, pixelSize: CGSize)? {
        let bytes = [UInt8](data.prefix(64 * 1024))
        func u16be(_ i: Int) -> Int { i + 1 < bytes.count ? Int(bytes[i]) << 8 | Int(bytes[i + 1]) : 0 }
        func u16le(_ i: Int) -> Int { i + 1 < bytes.count ? Int(bytes[i]) | Int(bytes[i + 1]) << 8 : 0 }
        func u32be(_ i: Int) -> Int { u16be(i) << 16 | u16be(i + 2) }
        func i32le(_ i: Int) -> Int { Int(Int32(bitPattern: UInt32(u16le(i)) | UInt32(u16le(i + 2)) << 16)) }
        func starts(_ prefix: [UInt8]) -> Bool { bytes.count >= prefix.count && Array(bytes[0..<prefix.count]) == prefix }

        if starts(pngSignature) {
            guard bytes.count >= 24, Array(bytes[12..<16]) == Array("IHDR".utf8) else { return ("public.png", .zero) }
            return ("public.png", CGSize(width: u32be(16), height: u32be(20)))
        }
        if starts(Array("GIF87a".utf8)) || starts(Array("GIF89a".utf8)) {
            return ("com.compuserve.gif", CGSize(width: u16le(6), height: u16le(8)))
        }
        if starts(Array("BM".utf8)) && bytes.count >= 26 {
            return ("com.microsoft.bmp", CGSize(width: abs(i32le(18)), height: abs(i32le(22))))
        }
        if starts([0xFF, 0xD8, 0xFF]) {
            return ("public.jpeg", jpegSize(bytes) ?? .zero)
        }
        if starts([0x49, 0x49, 0x2A, 0x00]) || starts([0x4D, 0x4D, 0x00, 0x2A]) {
            return ("public.tiff", .zero)
        }
        if starts([0x00, 0x00, 0x01, 0x00]) && bytes.count >= 8 {
            return ("com.microsoft.ico", CGSize(width: bytes[6] == 0 ? 256 : Int(bytes[6]),
                                                height: bytes[7] == 0 ? 256 : Int(bytes[7])))
        }
        if bytes.count >= 12 && Array(bytes[4..<8]) == Array("ftyp".utf8) {
            let brand = String(decoding: bytes[8..<12], as: UTF8.self)
            if ["heic", "heix", "hevc", "hevx", "heim", "heis", "mif1", "msf1"].contains(brand) {
                return ("public.heic", .zero)
            }
        }
        return nil
    }

    /// The size in a JPEG's start-of-frame segment.
    private static func jpegSize(_ bytes: [UInt8]) -> CGSize? {
        var i = 2
        while i + 9 < bytes.count {
            guard bytes[i] == 0xFF else { return nil }
            let marker = bytes[i + 1]
            if marker == 0xFF {
                i += 1
                continue
            }
            if marker == 0xD8 || marker == 0x01 || (0xD0...0xD7).contains(marker) {
                i += 2
                continue
            }
            let length = Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
            if (0xC0...0xCF).contains(marker) && marker != 0xC4 && marker != 0xC8 && marker != 0xCC {
                let height = Int(bytes[i + 5]) << 8 | Int(bytes[i + 6])
                let width = Int(bytes[i + 7]) << 8 | Int(bytes[i + 8])
                return CGSize(width: width, height: height)
            }
            i += 2 + length
        }
        return nil
    }

    /// A PNG of the bitmap: 8-bit RGBA with straight alpha, stored without
    /// compression.
    static func png(from bitmap: PlatformBitmap) -> Data {
        var raw: [UInt8] = []
        raw.reserveCapacity((bitmap.width * 4 + 1) * bitmap.height)
        bitmap.data.withUnsafeBytes { buffer in
            for y in 0..<bitmap.height {
                raw.append(0)
                for x in 0..<bitmap.width {
                    let offset = y * bitmap.bytesPerRow + x * 4
                    let blue = buffer[offset], green = buffer[offset + 1], red = buffer[offset + 2]
                    let alpha = buffer[offset + 3]
                    raw += [unpremultiply(red, alpha), unpremultiply(green, alpha), unpremultiply(blue, alpha), alpha]
                }
            }
        }
        var header = bigEndian(UInt32(bitmap.width)) + bigEndian(UInt32(bitmap.height))
        header += [8, 6, 0, 0, 0]
        var png = pngSignature
        appendChunk("IHDR", header, to: &png)
        appendChunk("IDAT", zlibStored(raw), to: &png)
        appendChunk("IEND", [], to: &png)
        return Data(png)
    }

    private static func unpremultiply(_ component: UInt8, _ alpha: UInt8) -> UInt8 {
        guard alpha != 0 else { return 0 }
        return UInt8(min(255, (Int(component) * 255 + Int(alpha) / 2) / Int(alpha)))
    }

    static func bigEndian(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    }

    static func appendChunk(_ type: String, _ data: [UInt8], to png: inout [UInt8]) {
        let typeBytes = Array(type.utf8)
        png += bigEndian(UInt32(data.count))
        png += typeBytes
        png += data
        png += bigEndian(crc32(typeBytes + data))
    }

    /// A zlib stream of stored (uncompressed) deflate blocks.
    static func zlibStored(_ data: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [0x78, 0x01]
        var start = 0
        repeat {
            let count = min(65_535, data.count - start)
            out.append(start + count == data.count ? 1 : 0)
            out += [UInt8(count & 0xFF), UInt8(count >> 8), UInt8(~count & 0xFF), UInt8((~count >> 8) & 0xFF)]
            out += data[start..<(start + count)]
            start += count
        } while start < data.count
        out += bigEndian(adler32(data))
        return out
    }

    private static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for byte in bytes { c = crcTable[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }

    static func adler32(_ bytes: [UInt8]) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in bytes {
            a = (a + UInt32(byte)) % 65_521
            b = (b + a) % 65_521
        }
        return b << 16 | a
    }
}
