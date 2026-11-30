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
