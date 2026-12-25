// Pixel layouts and the conversions between them.
//
// Every conversion in this module goes through `PixelLayout.convert`: the
// pixels of an image to what Windows Imaging Component encodes, decoded
// pixels to what an image states, a bitmap context's memory to and from the
// premultiplied BGRA surface Direct2D draws on. Components of 16 bits and
// floating-point components are first brought to 8 bits.
//
// Pixels are not colour-managed: converting between RGB and gray uses the
// Rec. 709 luma weights on the encoded values, which approximates a
// conversion between sRGB and a gray space of similar gamma. The one
// conversion that is exact is made before pixels come here: an image drawn
// into a gray context is first made the gray of the context's colour space
// (`ColorMath.convertToGray`), which these weights then leave as it is.

import ShimSupport

/// How one pixel of 8-bit components lies in memory.
package struct PixelLayout: Equatable, Sendable {
    package enum Model: Sendable { case rgb, gray, alphaOnly }
    package enum Alpha: Sendable {
        /// Opaque. A skip byte, if any, is written as 255.
        case none
        case straight
        case premultiplied
    }

    package var model: Model
    package var bytesPerPixel: Int
    /// Byte offsets of red, green and blue. For gray all three are the gray
    /// byte; for alpha-only they are unused.
    package var red: Int, green: Int, blue: Int
    package var alpha: Alpha
    /// The byte offset of alpha, when the layout has alpha.
    package var alphaOffset: Int
    /// A byte that is neither colour nor alpha.
    package var skipOffset: Int?

    package init(model: Model, bytesPerPixel: Int, red: Int, green: Int, blue: Int, alpha: Alpha,
                 alphaOffset: Int = 0, skipOffset: Int? = nil) {
        self.model = model
        self.bytesPerPixel = bytesPerPixel
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
        self.alphaOffset = alphaOffset
        self.skipOffset = skipOffset
    }

    /// Premultiplied B, G, R, A: what Direct2D draws on and WIC calls 32bppPBGRA.
    package static let pbgra = PixelLayout(model: .rgb, bytesPerPixel: 4, red: 2, green: 1, blue: 0,
                                           alpha: .premultiplied, alphaOffset: 3)
    /// Straight B, G, R, A: WIC's 32bppBGRA.
    package static let bgra = PixelLayout(model: .rgb, bytesPerPixel: 4, red: 2, green: 1, blue: 0,
                                          alpha: .straight, alphaOffset: 3)
    /// B, G, R and an unused byte: WIC's 32bppBGR.
    package static let bgrx = PixelLayout(model: .rgb, bytesPerPixel: 4, red: 2, green: 1, blue: 0,
                                          alpha: .none, skipOffset: 3)
    /// B, G, R: WIC's 24bppBGR.
    package static let bgr = PixelLayout(model: .rgb, bytesPerPixel: 3, red: 2, green: 1, blue: 0, alpha: .none)
    /// Straight R, G, B, A: WIC's 32bppRGBA.
    package static let rgba = PixelLayout(model: .rgb, bytesPerPixel: 4, red: 0, green: 1, blue: 2,
                                          alpha: .straight, alphaOffset: 3)
    /// Premultiplied R, G, B, A: WIC's 32bppPRGBA.
    package static let prgba = PixelLayout(model: .rgb, bytesPerPixel: 4, red: 0, green: 1, blue: 2,
                                           alpha: .premultiplied, alphaOffset: 3)
    /// R, G, B and an unused byte.
    package static let rgbx = PixelLayout(model: .rgb, bytesPerPixel: 4, red: 0, green: 1, blue: 2,
                                          alpha: .none, skipOffset: 3)
    /// One gray byte: WIC's 8bppGray.
    package static let gray = PixelLayout(model: .gray, bytesPerPixel: 1, red: 0, green: 0, blue: 0, alpha: .none)
    /// One alpha byte: WIC's 8bppAlpha.
    package static let alphaOnly = PixelLayout(model: .alphaOnly, bytesPerPixel: 1, red: 0, green: 0, blue: 0,
                                               alpha: .premultiplied, alphaOffset: 0)

    /// Whether the layout carries alpha.
    package var hasAlpha: Bool { alpha != .none }

    /// The layout an 8-bit-per-component bitmap description states, or nil
    /// when the description is not one of 8-bit RGB, gray or alpha-only.
    package init?(bitsPerComponent: Int, bitsPerPixel: Int, bitmapInfo: CGBitmapInfo, model: CGColorSpaceModel?) {
        guard bitsPerComponent == 8, let order = ComponentOrder(bitsPerPixel: bitsPerPixel, bitsPerComponent: 8,
                                                                bitmapInfo: bitmapInfo, model: model) else { return nil }
        self.init(model: order.model, bytesPerPixel: order.componentCount, red: 0, green: 0, blue: 0, alpha: order.alpha)
        // Logical component i lies at byte memoryIndex(i).
        if let index = order.alphaIndex { alphaOffset = order.memoryIndex(index) }
        if let index = order.skipIndex { skipOffset = order.memoryIndex(index) }
        switch order.model {
        case .rgb:
            red = order.memoryIndex(order.colorStart)
            green = order.memoryIndex(order.colorStart + 1)
            blue = order.memoryIndex(order.colorStart + 2)
        case .gray:
            red = order.memoryIndex(order.colorStart); green = red; blue = red
        case .alphaOnly:
            break
        }
    }

    /// Converts a rectangle of pixels from one layout to another. Rows start
    /// `sourceStride` and `targetStride` bytes apart.
    package static func convert(width: Int, height: Int,
                                from source: UnsafeRawPointer, sourceStride: Int, sourceLayout: PixelLayout,
                                to target: UnsafeMutableRawPointer, targetStride: Int, targetLayout: PixelLayout) {
        guard width > 0, height > 0 else { return }
        let rowBytes = width * targetLayout.bytesPerPixel
        if sourceLayout == targetLayout {
            for row in 0..<height {
                (target + row * targetStride).copyMemory(from: source + row * sourceStride, byteCount: rowBytes)
            }
            return
        }
        if sourceLayout.bytesPerPixel == 4, targetLayout.bytesPerPixel == 4, sourceLayout.model == .rgb,
           targetLayout.model == .rgb, sourceLayout.alpha == targetLayout.alpha {
            shuffle(width: width, height: height, from: source, sourceStride: sourceStride, sourceLayout: sourceLayout,
                    to: target, targetStride: targetStride, targetLayout: targetLayout)
            return
        }
        general(width: width, height: height, from: source, sourceStride: sourceStride, sourceLayout: sourceLayout,
                to: target, targetStride: targetStride, targetLayout: targetLayout)
    }

    /// Four-byte RGB to four-byte RGB with the same alpha: a byte permutation.
    private static func shuffle(width: Int, height: Int,
                                from source: UnsafeRawPointer, sourceStride: Int, sourceLayout s: PixelLayout,
                                to target: UnsafeMutableRawPointer, targetStride: Int, targetLayout t: PixelLayout) {
        // Where each target byte comes from; 4 means "write 255".
        var from: [Int] = [4, 4, 4, 4]
        from[t.red] = s.red
        from[t.green] = s.green
        from[t.blue] = s.blue
        if t.alpha != .none { from[t.alphaOffset] = s.alphaOffset }
        let f0 = from[0], f1 = from[1], f2 = from[2], f3 = from[3]
        for row in 0..<height {
            let input = (source + row * sourceStride).assumingMemoryBound(to: UInt8.self)
            let output = (target + row * targetStride).assumingMemoryBound(to: UInt8.self)
            var i = 0
            for _ in 0..<width {
                output[i] = f0 == 4 ? 255 : input[i + f0]
                output[i + 1] = f1 == 4 ? 255 : input[i + f1]
                output[i + 2] = f2 == 4 ? 255 : input[i + f2]
                output[i + 3] = f3 == 4 ? 255 : input[i + f3]
                i += 4
            }
        }
    }

    private static func general(width: Int, height: Int,
                                from source: UnsafeRawPointer, sourceStride: Int, sourceLayout s: PixelLayout,
                                to target: UnsafeMutableRawPointer, targetStride: Int, targetLayout t: PixelLayout) {
        let sourceAlphaOnly = s.model == .alphaOnly
        // An alpha-only source is premultiplied with no colour.
        let sourceAlpha: Alpha = sourceAlphaOnly ? .premultiplied : s.alpha
        let premultiply = sourceAlpha == .straight && t.alpha == .premultiplied
        let unpremultiply = sourceAlpha == .premultiplied && t.alpha == .straight
        let sbpp = s.bytesPerPixel, tbpp = t.bytesPerPixel
        let sr = s.red, sg = s.green, sb = s.blue, sa = s.alphaOffset
        let tr = t.red, tg = t.green, tb = t.blue, ta = t.alphaOffset
        let sourceHasAlpha = sourceAlpha != .none, targetHasAlpha = t.alpha != .none
        let targetModel = t.model
        let skip = t.skipOffset
        for row in 0..<height {
            let input = (source + row * sourceStride).assumingMemoryBound(to: UInt8.self)
            let output = (target + row * targetStride).assumingMemoryBound(to: UInt8.self)
            var i = 0, o = 0
            for _ in 0..<width {
                var r = 0, g = 0, b = 0
                if !sourceAlphaOnly {
                    r = Int(input[i + sr]); g = Int(input[i + sg]); b = Int(input[i + sb])
                }
                let a = sourceHasAlpha ? Int(input[i + sa]) : 255
                if premultiply {
                    r = multiply(r, a); g = multiply(g, a); b = multiply(b, a)
                } else if unpremultiply {
                    r = divide(r, a); g = divide(g, a); b = divide(b, a)
                }
                switch targetModel {
                case .rgb:
                    output[o + tr] = UInt8(r); output[o + tg] = UInt8(g); output[o + tb] = UInt8(b)
                case .gray:
                    output[o + tr] = UInt8(luma(r, g, b))
                case .alphaOnly:
                    break
                }
                if targetHasAlpha { output[o + ta] = UInt8(a) }
                if let skip { output[o + skip] = 255 }
                i += sbpp
                o += tbpp
            }
        }
    }

    /// c·a/255, rounded.
    @inline(__always)
    package static func multiply(_ c: Int, _ a: Int) -> Int {
        let product = c * a + 128
        return (product + (product >> 8)) >> 8
    }

    /// c·255/a, rounded and clamped; 0 where a is 0.
    @inline(__always)
    package static func divide(_ c: Int, _ a: Int) -> Int {
        a == 0 ? 0 : min(255, (c * 255 + a / 2) / a)
    }

    /// Rec. 709 luma of encoded components.
    @inline(__always)
    package static func luma(_ r: Int, _ g: Int, _ b: Int) -> Int {
        (r * 54 + g * 183 + b * 19 + 128) >> 8
    }
}

/// The order of the components of a pixel, as a bitmap description states
/// it: alpha before or after the colour, and the byte order that permutes
/// them in memory.
struct ComponentOrder {
    var model: PixelLayout.Model
    var alpha: PixelLayout.Alpha
    var componentCount: Int
    /// The logical index of the first colour component.
    var colorStart: Int
    var alphaIndex: Int?
    var skipIndex: Int?
    /// Bytes per component.
    var componentBytes: Int
    /// The permutation the byte order applies to whole pixels, when it is a
    /// 32-bit or 16-bit swap of components smaller than the swap.
    var reversedGroup: Int?
    /// Whether each component is stored little-endian, for components wider than a byte.
    var littleEndianComponents: Bool
    var floatComponents: Bool

    init?(bitsPerPixel: Int, bitsPerComponent: Int, bitmapInfo: CGBitmapInfo, model spaceModel: CGColorSpaceModel?) {
        let info = bitmapInfo.rawValue
        guard let alphaInfo = CGImageAlphaInfo(rawValue: info & CGBitmapInfo.alphaInfoMask.rawValue) else { return nil }
        let byteOrder = info & CGBitmapInfo.byteOrderMask.rawValue
        floatComponents = info & CGBitmapInfo.floatComponents.rawValue != 0
        guard bitsPerComponent % 8 == 0, bitsPerComponent > 0 else { return nil }
        componentBytes = bitsPerComponent / 8
        guard floatComponents ? componentBytes == 4 : componentBytes <= 2 else { return nil }

        if alphaInfo == .alphaOnly {
            model = .alphaOnly
        } else if spaceModel == .rgb {
            model = .rgb
        } else if spaceModel == .monochrome {
            model = .gray
        } else {
            return nil
        }
        let colorCount = model == .rgb ? 3 : model == .gray ? 1 : 0
        switch alphaInfo {
        case .none: alpha = .none; componentCount = colorCount; colorStart = 0
        case .premultipliedFirst: alpha = .premultiplied; componentCount = colorCount + 1; colorStart = 1; alphaIndex = 0
        case .premultipliedLast: alpha = .premultiplied; componentCount = colorCount + 1; colorStart = 0; alphaIndex = colorCount
        case .first: alpha = .straight; componentCount = colorCount + 1; colorStart = 1; alphaIndex = 0
        case .last: alpha = .straight; componentCount = colorCount + 1; colorStart = 0; alphaIndex = colorCount
        case .noneSkipFirst: alpha = .none; componentCount = colorCount + 1; colorStart = 1; skipIndex = 0
        case .noneSkipLast: alpha = .none; componentCount = colorCount + 1; colorStart = 0; skipIndex = colorCount
        case .alphaOnly: alpha = .premultiplied; componentCount = 1; colorStart = 0; alphaIndex = 0
        }
        guard bitsPerPixel == componentCount * bitsPerComponent else { return nil }

        let pixelBytes = componentCount * componentBytes
        switch byteOrder {
        case CGImageByteOrderInfo.orderDefault.rawValue, CGImageByteOrderInfo.order32Big.rawValue,
             CGImageByteOrderInfo.order16Big.rawValue:
            littleEndianComponents = false
        case CGImageByteOrderInfo.order32Little.rawValue:
            if componentBytes == 4 {
                littleEndianComponents = true
            } else if pixelBytes == 4 {
                littleEndianComponents = false
                reversedGroup = 4
            } else {
                return nil
            }
        case CGImageByteOrderInfo.order16Little.rawValue:
            if componentBytes == 2 {
                littleEndianComponents = true
            } else if componentBytes == 1, pixelBytes % 2 == 0 {
                littleEndianComponents = false
                reversedGroup = 2
            } else {
                return nil
            }
        default:
            return nil
        }
    }

    /// The memory position, in components, of logical component `index`.
    func memoryIndex(_ index: Int) -> Int {
        guard let group = reversedGroup else { return index }
        return (index / group) * group + (group - 1 - index % group)
    }
}
