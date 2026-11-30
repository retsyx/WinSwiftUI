// Colour spaces and colours.

import ShimSupport

/// The family a colour space belongs to.
public enum CGColorSpaceModel: Int32, Sendable {
    case unknown = -1
    case monochrome = 0
    case rgb = 1
    case cmyk = 2
    case lab = 3
    case deviceN = 4
    case indexed = 5
    case pattern = 6
    case XYZ = 7
}

/// A colour space: how colour component values are to be interpreted.
public final class CGColorSpace: Hashable, Sendable {
    // Apple declares these as CFString. See CoreGraphics.swift.
    public static let sRGB: NSString = "kCGColorSpaceSRGB"
    public static let linearSRGB: NSString = "kCGColorSpaceLinearSRGB"
    public static let extendedSRGB: NSString = "kCGColorSpaceExtendedSRGB"
    public static let extendedLinearSRGB: NSString = "kCGColorSpaceExtendedLinearSRGB"
    public static let displayP3: NSString = "kCGColorSpaceDisplayP3"
    public static let linearDisplayP3: NSString = "kCGColorSpaceLinearDisplayP3"
    public static let extendedDisplayP3: NSString = "kCGColorSpaceExtendedDisplayP3"
    public static let extendedLinearDisplayP3: NSString = "kCGColorSpaceExtendedLinearDisplayP3"
    public static let adobeRGB1998: NSString = "kCGColorSpaceAdobeRGB1998"
    public static let genericRGBLinear: NSString = "kCGColorSpaceGenericRGBLinear"
    public static let itur_709: NSString = "kCGColorSpaceITUR_709"
    public static let itur_2020: NSString = "kCGColorSpaceITUR_2020"
    public static let rommrgb: NSString = "kCGColorSpaceROMMRGB"
    public static let dcip3: NSString = "kCGColorSpaceDCIP3"
    public static let acescgLinear: NSString = "kCGColorSpaceACESCGLinear"
    public static let genericGrayGamma2_2: NSString = "kCGColorSpaceGenericGrayGamma2_2"
    public static let linearGray: NSString = "kCGColorSpaceLinearGray"
    public static let extendedGray: NSString = "kCGColorSpaceExtendedGray"
    public static let extendedLinearGray: NSString = "kCGColorSpaceExtendedLinearGray"
    public static let genericCMYK: NSString = "kCGColorSpaceGenericCMYK"
    public static let genericXYZ: NSString = "kCGColorSpaceGenericXYZ"
    public static let genericLab: NSString = "kCGColorSpaceGenericLab"

    private static let rgbNames: Set<String> = [
        "kCGColorSpaceSRGB", "kCGColorSpaceLinearSRGB", "kCGColorSpaceExtendedSRGB",
        "kCGColorSpaceExtendedLinearSRGB", "kCGColorSpaceDisplayP3", "kCGColorSpaceLinearDisplayP3",
        "kCGColorSpaceExtendedDisplayP3", "kCGColorSpaceExtendedLinearDisplayP3", "kCGColorSpaceAdobeRGB1998",
        "kCGColorSpaceGenericRGBLinear", "kCGColorSpaceITUR_709", "kCGColorSpaceITUR_2020", "kCGColorSpaceROMMRGB",
        "kCGColorSpaceDCIP3", "kCGColorSpaceACESCGLinear", "kCGColorSpaceGenericRGB", "kCGColorSpaceDeviceRGB",
    ]
    private static let grayNames: Set<String> = [
        "kCGColorSpaceGenericGrayGamma2_2", "kCGColorSpaceLinearGray", "kCGColorSpaceExtendedGray",
        "kCGColorSpaceExtendedLinearGray", "kCGColorSpaceGenericGray", "kCGColorSpaceDeviceGray",
    ]

    let identifier: String

    /// The family of the colour space.
    public let model: CGColorSpaceModel

    /// The number of colour components, not counting alpha.
    public let numberOfComponents: Int

    /// The colour space with one of the names above, or nil for a name that is
    /// not a known colour space.
    public convenience init?(name: NSString) {
        self.init(identifier: name as String)
    }

    init?(identifier: String) {
        if Self.rgbNames.contains(identifier) {
            model = .rgb; numberOfComponents = 3
        } else if Self.grayNames.contains(identifier) {
            model = .monochrome; numberOfComponents = 1
        } else if identifier == "kCGColorSpaceGenericCMYK" || identifier == "kCGColorSpaceDeviceCMYK" {
            model = .cmyk; numberOfComponents = 4
        } else if identifier == "kCGColorSpaceGenericXYZ" {
            model = .XYZ; numberOfComponents = 3
        } else if identifier == "kCGColorSpaceGenericLab" {
            model = .lab; numberOfComponents = 3
        } else {
            return nil
        }
        self.identifier = identifier
    }

    /// The name the colour space was created with.
    public var name: NSString? { identifier as NSString }

    /// Whether the space is an RGB space with a gamut wider than sRGB's.
    public var isWideGamutRGB: Bool {
        ["kCGColorSpaceDisplayP3", "kCGColorSpaceLinearDisplayP3", "kCGColorSpaceExtendedDisplayP3",
         "kCGColorSpaceExtendedLinearDisplayP3", "kCGColorSpaceAdobeRGB1998", "kCGColorSpaceITUR_2020",
         "kCGColorSpaceROMMRGB", "kCGColorSpaceDCIP3", "kCGColorSpaceACESCGLinear"].contains(identifier)
    }

    public static func == (lhs: CGColorSpace, rhs: CGColorSpace) -> Bool { lhs.identifier == rhs.identifier }
    public func hash(into hasher: inout Hasher) { hasher.combine(identifier) }
}

/// The device-dependent RGB colour space.
public func CGColorSpaceCreateDeviceRGB() -> CGColorSpace { CGColorSpace(identifier: "kCGColorSpaceDeviceRGB")! }

/// The device-dependent grayscale colour space.
public func CGColorSpaceCreateDeviceGray() -> CGColorSpace { CGColorSpace(identifier: "kCGColorSpaceDeviceGray")! }

/// The device-dependent CMYK colour space.
public func CGColorSpaceCreateDeviceCMYK() -> CGColorSpace { CGColorSpace(identifier: "kCGColorSpaceDeviceCMYK")! }

/// A colour: component values, the last of which is alpha, in a colour space.
public final class CGColor: Hashable, Sendable {
    private let space: CGColorSpace
    private let values: [CGFloat]

    private init(space: CGColorSpace, values: [CGFloat]) {
        self.space = space
        self.values = values
    }

    /// A colour in the generic RGB colour space.
    public convenience init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        self.init(space: CGColorSpace(identifier: "kCGColorSpaceGenericRGB")!, values: [red, green, blue, alpha])
    }

    /// A colour in the generic gray colour space.
    public convenience init(gray: CGFloat, alpha: CGFloat) {
        self.init(space: CGColorSpace(identifier: "kCGColorSpaceGenericGray")!, values: [gray, alpha])
    }

    /// A colour in the sRGB colour space.
    public convenience init(srgbRed red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        self.init(space: CGColorSpace(identifier: "kCGColorSpaceSRGB")!, values: [red, green, blue, alpha])
    }

    /// A colour in the generic gray colour space with a gamma of 2.2.
    public convenience init(genericGrayGamma2_2Gray gray: CGFloat, alpha: CGFloat) {
        self.init(space: CGColorSpace(identifier: "kCGColorSpaceGenericGrayGamma2_2")!, values: [gray, alpha])
    }

    /// A colour in the generic CMYK colour space.
    public convenience init(genericCMYKCyan cyan: CGFloat, magenta: CGFloat, yellow: CGFloat, black: CGFloat,
                            alpha: CGFloat) {
        self.init(space: CGColorSpace(identifier: "kCGColorSpaceGenericCMYK")!,
                  values: [cyan, magenta, yellow, black, alpha])
    }

    /// A colour in `space`. `components` must point at one value for each of
    /// the space's components, followed by alpha.
    public convenience init?(colorSpace space: CGColorSpace, components: UnsafePointer<CGFloat>) {
        let count = space.numberOfComponents + 1
        self.init(space: space, values: Array(UnsafeBufferPointer(start: components, count: count)))
    }

    public static let white = CGColor(gray: 1, alpha: 1)
    public static let black = CGColor(gray: 0, alpha: 1)
    public static let clear = CGColor(gray: 0, alpha: 0)

    public var colorSpace: CGColorSpace? { space }

    /// The component values, alpha last.
    public var components: [CGFloat]? { values }

    /// The number of components, including alpha.
    public var numberOfComponents: Int { values.count }

    public var alpha: CGFloat { values[values.count - 1] }

    /// The same colour with another alpha value.
    public func copy(alpha: CGFloat) -> CGColor? {
        var copied = values
        copied[copied.count - 1] = alpha
        return CGColor(space: space, values: copied)
    }

    /// The colour converted to another colour space. Apple's `options` is a
    /// CFDictionary. The conversion is by the spaces' mathematics, without
    /// gamut mapping, so `intent` makes no difference; see ColorMath.
    public func converted(to space: CGColorSpace, intent: CGColorRenderingIntent, options: NSDictionary?) -> CGColor? {
        let (red, green, blue) = ColorMath.linearSRGB(of: self)
        let converted = ColorMath.components(fromLinearSRGB: red, green, blue, in: space)
        return CGColor(space: space, values: converted + [alpha])
    }

    /// The colour as sRGB components, unclamped, and alpha.
    package var sRGBComponents: (red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        let (red, green, blue) = ColorMath.linearSRGB(of: self)
        return (ColorMath.sRGBEncode(red), ColorMath.sRGBEncode(green), ColorMath.sRGBEncode(blue), alpha)
    }

    public static func == (lhs: CGColor, rhs: CGColor) -> Bool {
        lhs.space == rhs.space && lhs.values == rhs.values
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(space)
        hasher.combine(values)
    }
}
