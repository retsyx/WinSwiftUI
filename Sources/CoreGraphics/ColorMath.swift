// Colour conversion by the colour spaces' mathematics, with no colour
// management engine.
//
// sRGB, linear sRGB, Display P3 (and their extended and linear forms), and
// the gray spaces convert exactly: through linear sRGB, with the sRGB transfer
// function, the Display P3 primaries (both D65) and luminance for gray.
// Generic gray and device gray are taken to be gamma 2.2, as Apple's generic
// gray has been since Mac OS X 10.6.
//
// Approximations, all marked where they happen:
// - Every other RGB space converts as if it were sRGB (or linear sRGB, for
//   the spaces whose names say they are linear): Generic RGB, device RGB,
//   Adobe RGB, ITU-R 709 and 2020, ROMM, DCI-P3, ACEScg.
// - CMYK converts by the naive formula R = (1 − C)(1 − K), with no ink model.
// - Lab and XYZ are not converted at all: they trap.
// - Rendering intent makes no difference: out-of-gamut values are clamped,
//   except into an extended space.
//
// Pixels are converted too where an image is drawn into a gray context
// (`convertToGray`); between RGB spaces they are not (PixelLayout.swift).

import ShimSupport

enum ColorMath {
    enum Kind { case rgb, gray, cmyk }
    enum Transfer { case sRGB, linear, gamma22 }

    struct Space {
        var kind: Kind
        var transfer: Transfer
        var displayP3 = false
        /// Values outside 0...1 are kept, not clamped.
        var extended = false
    }

    static func space(_ space: CGColorSpace) -> Space {
        switch space.identifier {
        case "kCGColorSpaceSRGB": return Space(kind: .rgb, transfer: .sRGB)
        case "kCGColorSpaceExtendedSRGB": return Space(kind: .rgb, transfer: .sRGB, extended: true)
        case "kCGColorSpaceLinearSRGB": return Space(kind: .rgb, transfer: .linear)
        case "kCGColorSpaceExtendedLinearSRGB": return Space(kind: .rgb, transfer: .linear, extended: true)
        case "kCGColorSpaceDisplayP3": return Space(kind: .rgb, transfer: .sRGB, displayP3: true)
        case "kCGColorSpaceExtendedDisplayP3": return Space(kind: .rgb, transfer: .sRGB, displayP3: true, extended: true)
        case "kCGColorSpaceLinearDisplayP3": return Space(kind: .rgb, transfer: .linear, displayP3: true)
        case "kCGColorSpaceExtendedLinearDisplayP3":
            return Space(kind: .rgb, transfer: .linear, displayP3: true, extended: true)
        case "kCGColorSpaceGenericGrayGamma2_2", "kCGColorSpaceGenericGray", "kCGColorSpaceDeviceGray":
            return Space(kind: .gray, transfer: .gamma22)
        case "kCGColorSpaceExtendedGray": return Space(kind: .gray, transfer: .gamma22, extended: true)
        case "kCGColorSpaceLinearGray": return Space(kind: .gray, transfer: .linear)
        case "kCGColorSpaceExtendedLinearGray": return Space(kind: .gray, transfer: .linear, extended: true)
        case "kCGColorSpaceGenericCMYK", "kCGColorSpaceDeviceCMYK": return Space(kind: .cmyk, transfer: .sRGB)
        case "kCGColorSpaceGenericRGBLinear", "kCGColorSpaceACESCGLinear":
            // Approximation: linear, but with sRGB's primaries rather than the space's own.
            return Space(kind: .rgb, transfer: .linear)
        case "kCGColorSpaceGenericXYZ", "kCGColorSpaceGenericLab":
            unimplemented("colour conversion to or from the XYZ and Lab colour spaces")
        default:
            // Approximation: any other RGB space converts as sRGB.
            return Space(kind: .rgb, transfer: .sRGB)
        }
    }

    // MARK: Transfer functions

    static func sRGBDecode(_ value: CGFloat) -> CGFloat {
        let magnitude = abs(Double(value))
        let linear = magnitude <= 0.04045 ? magnitude / 12.92 : pow((magnitude + 0.055) / 1.055, 2.4)
        return CGFloat(value < 0 ? -linear : linear)
    }

    static func sRGBEncode(_ value: CGFloat) -> CGFloat {
        let magnitude = abs(Double(value))
        let encoded = magnitude <= 0.003_130_8 ? magnitude * 12.92 : 1.055 * pow(magnitude, 1 / 2.4) - 0.055
        return CGFloat(value < 0 ? -encoded : encoded)
    }

    static func decode(_ value: CGFloat, _ transfer: Transfer) -> CGFloat {
        switch transfer {
        case .sRGB: return sRGBDecode(value)
        case .linear: return value
        case .gamma22: return CGFloat(value < 0 ? -pow(Double(-value), 2.2) : pow(Double(value), 2.2))
        }
    }

    static func encode(_ value: CGFloat, _ transfer: Transfer) -> CGFloat {
        switch transfer {
        case .sRGB: return sRGBEncode(value)
        case .linear: return value
        case .gamma22: return CGFloat(value < 0 ? -pow(Double(-value), 1 / 2.2) : pow(Double(value), 1 / 2.2))
        }
    }

    // MARK: Primaries

    /// Linear Display P3 to linear sRGB; both have the D65 white point.
    static func sRGB(fromP3 r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
        (1.224_940_2 * r - 0.224_940_4 * g,
         -0.042_056_9 * r + 1.042_057_1 * g,
         -0.019_637_6 * r - 0.078_636_1 * g + 1.098_273_5 * b)
    }

    /// Linear sRGB to linear Display P3.
    static func p3(fromSRGB r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
        (0.822_462_1 * r + 0.177_538_0 * g,
         0.033_194_1 * r + 0.966_805_8 * g,
         0.017_082_7 * r + 0.072_397_4 * g + 0.910_519_9 * b)
    }

    /// The relative luminance of a linear sRGB colour.
    static func luminance(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGFloat {
        0.212_639 * r + 0.715_169 * g + 0.072_192 * b
    }

    // MARK: Images into gray
    //
    // An image drawn into a gray context becomes gray as a colour does: each
    // pixel's luminance, worked out in linear light from the image's colour
    // space, in the encoding of the context's gray space. In a linear gray
    // context a pixel's value is then its luminance itself.

    /// Rewrites premultiplied B, G, R, A pixels of an image in `source` so
    /// that blue, green and red are all the gray the pixel is in `target`,
    /// premultiplied as before. Alpha stays.
    static func convertToGray(_ pixels: inout [UInt8], from source: CGColorSpace?, to target: CGColorSpace) {
        let from = source.map(space) ?? Space(kind: .rgb, transfer: .sRGB)
        let into = space(target)
        // Luminance in 20 fractional bits: one table per component, each already weighted.
        let one = 1 << 20
        let weights: (CGFloat, CGFloat, CGFloat)
        if from.kind == .rgb, from.displayP3 {
            let red = sRGB(fromP3: 1, 0, 0), green = sRGB(fromP3: 0, 1, 0), blue = sRGB(fromP3: 0, 0, 1)
            weights = (luminance(red.0, red.1, red.2), luminance(green.0, green.1, green.2), luminance(blue.0, blue.1, blue.2))
        } else {
            // A gray image has one value in all three, and the weights add up to one.
            weights = (luminance(1, 0, 0), luminance(0, 1, 0), luminance(0, 0, 1))
        }
        let transfer = from.kind == .cmyk ? Transfer.sRGB : from.transfer
        func table(_ weight: CGFloat) -> [Int] {
            (0..<256).map { Int((Double(decode(CGFloat($0) / 255, transfer)) * Double(weight) * Double(one)).rounded()) }
        }
        let red = table(weights.0), green = table(weights.1), blue = table(weights.2)
        // The encoding of the target, by the luminance's upper 16 bits.
        var encoded: [UInt8] = []
        if into.transfer != .linear {
            encoded = (0...65536).map { UInt8((min(1, max(0, Double(encode(CGFloat($0) / 65536, into.transfer)))) * 255).rounded()) }
        }
        let linear = into.transfer == .linear
        pixels.withUnsafeMutableBufferPointer { buffer in
            red.withUnsafeBufferPointer { red in
                green.withUnsafeBufferPointer { green in
                    blue.withUnsafeBufferPointer { blue in
                        encoded.withUnsafeBufferPointer { encoded in
                            var index = 0
                            let count = buffer.count
                            while index + 3 < count {
                                let alpha = Int(buffer[index + 3])
                                if alpha != 0 {
                                    var b = Int(buffer[index]), g = Int(buffer[index + 1]), r = Int(buffer[index + 2])
                                    if alpha != 255 {
                                        b = PixelLayout.divide(b, alpha); g = PixelLayout.divide(g, alpha); r = PixelLayout.divide(r, alpha)
                                    }
                                    let luminance = min(one, red[r] + green[g] + blue[b])
                                    var gray = linear ? (luminance * 255 + one / 2) >> 20 : Int(encoded[luminance >> 4])
                                    if alpha != 255 { gray = PixelLayout.multiply(gray, alpha) }
                                    let value = UInt8(gray)
                                    buffer[index] = value
                                    buffer[index + 1] = value
                                    buffer[index + 2] = value
                                }
                                index += 4
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Conversions

    /// A colour's components, not counting alpha, as linear sRGB.
    static func linearSRGB(of color: CGColor) -> (CGFloat, CGFloat, CGFloat) {
        let values = color.components ?? []
        guard let colorSpace = color.colorSpace else { return (0, 0, 0) }
        let space = space(colorSpace)
        switch space.kind {
        case .gray:
            let y = decode(values.first ?? 0, space.transfer)
            return (y, y, y)
        case .cmyk:
            // Approximation: the naive formula, read as sRGB.
            let c = values[0], m = values[1], y = values[2], k = values[3]
            return (sRGBDecode((1 - c) * (1 - k)), sRGBDecode((1 - m) * (1 - k)), sRGBDecode((1 - y) * (1 - k)))
        case .rgb:
            let r = decode(values[0], space.transfer), g = decode(values[1], space.transfer)
            let b = decode(values[2], space.transfer)
            return space.displayP3 ? sRGB(fromP3: r, g, b) : (r, g, b)
        }
    }

    /// The components, not counting alpha, of a linear sRGB colour in `colorSpace`.
    static func components(fromLinearSRGB r: CGFloat, _ g: CGFloat, _ b: CGFloat,
                           in colorSpace: CGColorSpace) -> [CGFloat] {
        let space = space(colorSpace)
        func finish(_ value: CGFloat) -> CGFloat { space.extended ? value : min(1, max(0, value)) }
        switch space.kind {
        case .gray:
            return [finish(encode(luminance(r, g, b), space.transfer))]
        case .cmyk:
            let red = min(1, max(0, sRGBEncode(r))), green = min(1, max(0, sRGBEncode(g)))
            let blue = min(1, max(0, sRGBEncode(b)))
            let k = 1 - max(red, green, blue)
            guard k < 1 else { return [0, 0, 0, 1] }
            return [(1 - red - k) / (1 - k), (1 - green - k) / (1 - k), (1 - blue - k) / (1 - k), k]
        case .rgb:
            let (x, y, z) = space.displayP3 ? p3(fromSRGB: r, g, b) : (r, g, b)
            return [finish(encode(x, space.transfer)), finish(encode(y, space.transfer)),
                    finish(encode(z, space.transfer))]
        }
    }
}
