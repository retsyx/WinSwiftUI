import ShimSupport
import WSUPlatform

/// A colour space: the meaning of a colour's component values.
open class NSColorSpace: NSObject, @unchecked Sendable {
    public enum Model: Int, Sendable {
        case unknown = -1
        case gray = 0
        case rgb = 1
        case cmyk = 2
        case lab = 3
        case deviceN = 4
        case indexed = 5
        case patterned = 6
    }

    enum _Identity: String {
        case sRGB, extendedSRGB, displayP3, genericRGB, deviceRGB, adobeRGB1998
        case genericGray, genericGamma22Gray, extendedGenericGamma22Gray, deviceGray
        case genericCMYK, deviceCMYK
    }

    let _identity: _Identity

    init(_ identity: _Identity) {
        _identity = identity
        super.init()
    }

    public static let sRGB = NSColorSpace(.sRGB)
    public static let extendedSRGB = NSColorSpace(.extendedSRGB)
    public static let displayP3 = NSColorSpace(.displayP3)
    public static let genericRGB = NSColorSpace(.genericRGB)
    public static let deviceRGB = NSColorSpace(.deviceRGB)
    public static let adobeRGB1998 = NSColorSpace(.adobeRGB1998)
    public static let genericGray = NSColorSpace(.genericGray)
    public static let genericGamma22Gray = NSColorSpace(.genericGamma22Gray)
    public static let extendedGenericGamma22Gray = NSColorSpace(.extendedGenericGamma22Gray)
    public static let deviceGray = NSColorSpace(.deviceGray)
    public static let genericCMYK = NSColorSpace(.genericCMYK)
    public static let deviceCMYK = NSColorSpace(.deviceCMYK)

    open var colorSpaceModel: Model {
        switch _identity {
        case .sRGB, .extendedSRGB, .displayP3, .genericRGB, .deviceRGB, .adobeRGB1998: return .rgb
        case .genericGray, .genericGamma22Gray, .extendedGenericGamma22Gray, .deviceGray: return .gray
        case .genericCMYK, .deviceCMYK: return .cmyk
        }
    }

    /// The number of components, not counting alpha.
    open var numberOfColorComponents: Int {
        switch colorSpaceModel {
        case .gray: return 1
        case .cmyk: return 4
        default: return 3
        }
    }

    open var localizedName: String? { _identity.rawValue }

    /// The Core Graphics colour space with the same meaning.
    open var cgColorSpace: CGColorSpace? {
        switch _identity {
        case .sRGB: return CGColorSpace(name: CGColorSpace.sRGB)
        case .extendedSRGB: return CGColorSpace(name: CGColorSpace.extendedSRGB)
        case .displayP3: return CGColorSpace(name: CGColorSpace.displayP3)
        case .genericRGB: return CGColorSpace(name: "kCGColorSpaceGenericRGB")
        case .deviceRGB: return CGColorSpaceCreateDeviceRGB()
        case .adobeRGB1998: return CGColorSpace(name: CGColorSpace.adobeRGB1998)
        case .genericGray: return CGColorSpace(name: "kCGColorSpaceGenericGray")
        case .genericGamma22Gray: return CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)
        case .extendedGenericGamma22Gray: return CGColorSpace(name: CGColorSpace.extendedGray)
        case .deviceGray: return CGColorSpaceCreateDeviceGray()
        case .genericCMYK: return CGColorSpace(name: CGColorSpace.genericCMYK)
        case .deviceCMYK: return CGColorSpaceCreateDeviceCMYK()
        }
    }

    /// The colour space with the meaning of a Core Graphics one, if AppKit
    /// has it.
    static func _matching(_ space: CGColorSpace) -> NSColorSpace? {
        let all: [NSColorSpace] = [.sRGB, .extendedSRGB, .displayP3, .genericRGB, .deviceRGB, .adobeRGB1998, .genericGray,
                                   .genericGamma22Gray, .extendedGenericGamma22Gray, .deviceGray, .genericCMYK, .deviceCMYK]
        return all.first { $0.cgColorSpace == space }
    }

    open override func isEqual(_ object: Any?) -> Bool {
        (object as? NSColorSpace)?._identity == _identity
    }

    open override var hash: Int { _identity.hashValue }
}

/// A colour: component values in a colour space, a named system colour, or a
/// pattern. Immutable.
///
/// Component colours are stored and compared here. A system colour's values
/// depend on the appearance and come from the platform layer, and so does any
/// conversion between colour spaces that is not the identity.
open class NSColor: NSObject, NSCopying, @unchecked Sendable {
    public enum ColorType: Int, Sendable {
        case componentBased = 0
        case pattern = 1
        case catalog = 2
    }

    public typealias Name = String

    enum _Storage {
        /// Red, green, blue and alpha in an RGB colour space.
        case rgb(NSColorSpace, CGFloat, CGFloat, CGFloat, CGFloat)
        /// White and alpha in a grey colour space.
        case gray(NSColorSpace, CGFloat, CGFloat)
        /// Any other component colour; the last component is alpha.
        case components(NSColorSpace, [CGFloat])
        /// A system colour, resolved against the current appearance.
        case catalog(String)
        /// An asset catalogue colour.
        case named(String, Bundle?)
        case pattern(NSImage)
        /// What `NSColor()` makes: a colour with no value.
        case abstract
        /// A colour whose provider gives its value for the appearance in effect.
        case dynamic(_NSDynamicColorProvider)
    }

    /// Core Foundation's type word (`_wsuCFTypeInfo`): it must stay the first
    /// stored property, so that values of attributes compare.
    let _cfTypeInfo = _wsuCFTypeInfo

    let _storage: _Storage

    init(_ storage: _Storage) {
        _storage = storage
        super.init()
    }

    public override convenience init() { self.init(.abstract) }

    // MARK: Creating colours

    public convenience init(srgbRed red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        self.init(.rgb(.sRGB, red, green, blue, alpha))
    }

    /// A colour in the extended sRGB space, whose components may lie outside 0...1.
    public convenience init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        self.init(.rgb(.extendedSRGB, red, green, blue, alpha))
    }

    public convenience init(displayP3Red red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        self.init(.rgb(.displayP3, red, green, blue, alpha))
    }

    public convenience init(calibratedRed red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        self.init(.rgb(.genericRGB, red, green, blue, alpha))
    }

    public convenience init(deviceRed red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        self.init(.rgb(.deviceRGB, red, green, blue, alpha))
    }

    /// A grey in the extended generic gamma 2.2 space.
    public convenience init(white: CGFloat, alpha: CGFloat) {
        self.init(.gray(.extendedGenericGamma22Gray, white, alpha))
    }

    public convenience init(calibratedWhite white: CGFloat, alpha: CGFloat) {
        self.init(.gray(.genericGray, white, alpha))
    }

    public convenience init(deviceWhite white: CGFloat, alpha: CGFloat) {
        self.init(.gray(.deviceGray, white, alpha))
    }

    public convenience init(genericGamma22White white: CGFloat, alpha: CGFloat) {
        self.init(.gray(.genericGamma22Gray, white, alpha))
    }

    public convenience init(hue: CGFloat, saturation: CGFloat, brightness: CGFloat, alpha: CGFloat) {
        let (r, g, b) = NSColor._rgb(hue: hue, saturation: saturation, brightness: brightness)
        self.init(.rgb(.extendedSRGB, r, g, b, alpha))
    }

    public convenience init(calibratedHue hue: CGFloat, saturation: CGFloat, brightness: CGFloat, alpha: CGFloat) {
        let (r, g, b) = NSColor._rgb(hue: hue, saturation: saturation, brightness: brightness)
        self.init(.rgb(.genericRGB, r, g, b, alpha))
    }

    public convenience init(deviceHue hue: CGFloat, saturation: CGFloat, brightness: CGFloat, alpha: CGFloat) {
        let (r, g, b) = NSColor._rgb(hue: hue, saturation: saturation, brightness: brightness)
        self.init(.rgb(.deviceRGB, r, g, b, alpha))
    }

    public convenience init(colorSpace space: NSColorSpace, hue: CGFloat, saturation: CGFloat, brightness: CGFloat, alpha: CGFloat) {
        precondition(space.colorSpaceModel == .rgb, "hue, saturation and brightness need an RGB colour space")
        let (r, g, b) = NSColor._rgb(hue: hue, saturation: saturation, brightness: brightness)
        self.init(.rgb(space, r, g, b, alpha))
    }

    /// A colour from `numberOfComponents` values, the last of which is alpha.
    public convenience init(colorSpace space: NSColorSpace, components: UnsafePointer<CGFloat>, count numberOfComponents: Int) {
        let values = Array(UnsafeBufferPointer(start: components, count: numberOfComponents))
        precondition(values.count == space.numberOfColorComponents + 1, "wrong number of components for the colour space")
        switch space.colorSpaceModel {
        case .rgb: self.init(.rgb(space, values[0], values[1], values[2], values[3]))
        case .gray: self.init(.gray(space, values[0], values[1]))
        default: self.init(.components(space, values))
        }
    }

    /// A colour from the asset catalogue of `bundle`, or of the main bundle.
    public convenience init?(named name: Name, bundle: Bundle? = nil) { unimplemented() }

    public convenience init(patternImage image: NSImage) {
        self.init(.pattern(image))
    }

    /// A colour whose value `dynamicProvider` gives for the appearance in
    /// effect each time the colour is used: when it is converted, drawn with
    /// or asked for its components. A provider may give another dynamic or
    /// system colour, which is resolved in turn.
    public convenience init(name colorName: NSColor.Name?, dynamicProvider: @escaping @Sendable (NSAppearance) -> NSColor) {
        self.init(.dynamic(_NSDynamicColorProvider(name: colorName, provider: dynamicProvider)))
    }

    /// A colour equal to `color`: the same components, system colour,
    /// pattern or provider. For the SwiftUI module.
    package convenience init(_copying color: NSColor) {
        self.init(color._storage)
    }

    /// A colour with a Core Graphics colour's components, or nil when its
    /// colour space is one AppKit has no name for.
    public convenience init?(cgColor: CGColor) {
        guard let cgSpace = cgColor.colorSpace, let space = NSColorSpace._matching(cgSpace),
              let values = cgColor.components, values.count == space.numberOfColorComponents + 1 else { return nil }
        switch space.colorSpaceModel {
        case .rgb: self.init(.rgb(space, values[0], values[1], values[2], values[3]))
        case .gray: self.init(.gray(space, values[0], values[1]))
        default: self.init(.components(space, values))
        }
    }

    private static func _rgb(hue: CGFloat, saturation: CGFloat, brightness: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
        guard saturation != 0 else { return (brightness, brightness, brightness) }
        let h = (hue - hue.rounded(.down)) * 6
        let sector = Int(h) % 6
        let f = h - CGFloat(Int(h))
        let p = brightness * (1 - saturation)
        let q = brightness * (1 - saturation * f)
        let t = brightness * (1 - saturation * (1 - f))
        switch sector {
        case 0: return (brightness, t, p)
        case 1: return (q, brightness, p)
        case 2: return (p, brightness, t)
        case 3: return (p, q, brightness)
        case 4: return (t, p, brightness)
        default: return (brightness, p, q)
        }
    }

    // MARK: Fixed colours

    public static let black = NSColor(genericGamma22White: 0, alpha: 1)
    public static let darkGray = NSColor(genericGamma22White: 1.0 / 3, alpha: 1)
    public static let lightGray = NSColor(genericGamma22White: 2.0 / 3, alpha: 1)
    public static let white = NSColor(genericGamma22White: 1, alpha: 1)
    public static let gray = NSColor(genericGamma22White: 0.5, alpha: 1)
    public static let clear = NSColor(genericGamma22White: 0, alpha: 0)
    public static let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    public static let green = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
    public static let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
    public static let cyan = NSColor(srgbRed: 0, green: 1, blue: 1, alpha: 1)
    public static let yellow = NSColor(srgbRed: 1, green: 1, blue: 0, alpha: 1)
    public static let magenta = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
    public static let orange = NSColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1)
    public static let purple = NSColor(srgbRed: 0.5, green: 0, blue: 0.5, alpha: 1)
    public static let brown = NSColor(srgbRed: 0.6, green: 0.4, blue: 0.2, alpha: 1)

    // MARK: System colours

    public static let labelColor = NSColor(.catalog("labelColor"))
    public static let secondaryLabelColor = NSColor(.catalog("secondaryLabelColor"))
    public static let tertiaryLabelColor = NSColor(.catalog("tertiaryLabelColor"))
    public static let quaternaryLabelColor = NSColor(.catalog("quaternaryLabelColor"))
    public static let textColor = NSColor(.catalog("textColor"))
    public static let placeholderTextColor = NSColor(.catalog("placeholderTextColor"))
    public static let selectedTextColor = NSColor(.catalog("selectedTextColor"))
    public static let textBackgroundColor = NSColor(.catalog("textBackgroundColor"))
    public static let selectedTextBackgroundColor = NSColor(.catalog("selectedTextBackgroundColor"))
    public static let unemphasizedSelectedTextColor = NSColor(.catalog("unemphasizedSelectedTextColor"))
    public static let unemphasizedSelectedTextBackgroundColor = NSColor(.catalog("unemphasizedSelectedTextBackgroundColor"))
    public static let keyboardFocusIndicatorColor = NSColor(.catalog("keyboardFocusIndicatorColor"))
    public static let linkColor = NSColor(.catalog("linkColor"))
    public static let separatorColor = NSColor(.catalog("separatorColor"))
    public static let gridColor = NSColor(.catalog("gridColor"))
    public static let selectedContentBackgroundColor = NSColor(.catalog("selectedContentBackgroundColor"))
    /// The colour of text on selected content that has the keyboard's
    /// attention, such as a table's selected row.
    public static let alternateSelectedControlTextColor = NSColor(.catalog("alternateSelectedControlTextColor"))
    /// The background colours of the rows of a table that alternates
    /// them: the even rows' first.
    public static let alternatingContentBackgroundColors: [NSColor] = [
        NSColor(.catalog("alternatingEvenContentBackgroundColor")), NSColor(.catalog("alternatingOddContentBackgroundColor")),
    ]
    public static let unemphasizedSelectedContentBackgroundColor = NSColor(.catalog("unemphasizedSelectedContentBackgroundColor"))
    public static let windowBackgroundColor = NSColor(.catalog("windowBackgroundColor"))
    public static let underPageBackgroundColor = NSColor(.catalog("underPageBackgroundColor"))
    public static let controlBackgroundColor = NSColor(.catalog("controlBackgroundColor"))
    public static let controlColor = NSColor(.catalog("controlColor"))
    public static let controlTextColor = NSColor(.catalog("controlTextColor"))
    public static let disabledControlTextColor = NSColor(.catalog("disabledControlTextColor"))
    public static let selectedControlColor = NSColor(.catalog("selectedControlColor"))
    public static let selectedControlTextColor = NSColor(.catalog("selectedControlTextColor"))
    public static let windowFrameTextColor = NSColor(.catalog("windowFrameTextColor"))
    public static let headerTextColor = NSColor(.catalog("headerTextColor"))
    public static let shadowColor = NSColor(.catalog("shadowColor"))
    public static let highlightColor = NSColor(.catalog("highlightColor"))
    public static let systemRed = NSColor(.catalog("systemRedColor"))
    public static let systemGreen = NSColor(.catalog("systemGreenColor"))
    public static let systemBlue = NSColor(.catalog("systemBlueColor"))
    public static let systemOrange = NSColor(.catalog("systemOrangeColor"))
    public static let systemYellow = NSColor(.catalog("systemYellowColor"))
    public static let systemBrown = NSColor(.catalog("systemBrownColor"))
    public static let systemPink = NSColor(.catalog("systemPinkColor"))
    public static let systemPurple = NSColor(.catalog("systemPurpleColor"))
    public static let systemTeal = NSColor(.catalog("systemTealColor"))
    public static let systemIndigo = NSColor(.catalog("systemIndigoColor"))
    public static let systemMint = NSColor(.catalog("systemMintColor"))
    public static let systemCyan = NSColor(.catalog("systemCyanColor"))
    public static let systemGray = NSColor(.catalog("systemGrayColor"))

    /// The accent colour the user chose for controls.
    open class var controlAccentColor: NSColor { _controlAccentColor }
    private static let _controlAccentColor = NSColor(.catalog("controlAccentColor"))

    // MARK: Inspecting a colour

    open var type: ColorType {
        switch _storage {
        case .rgb, .gray, .components, .abstract: return .componentBased
        case .catalog, .named, .dynamic: return .catalog
        case .pattern: return .pattern
        }
    }

    /// The colour space of a component colour. Asking any other colour is an error.
    open var colorSpace: NSColorSpace {
        switch _storage {
        case .rgb(let space, _, _, _, _), .gray(let space, _, _), .components(let space, _): return space
        default: fatalError("NSColor.colorSpace is valid only for a component-based colour")
        }
    }

    private var _rgb: (CGFloat, CGFloat, CGFloat, CGFloat) {
        guard case .rgb(_, let r, let g, let b, let a) = _storage else {
            fatalError("this NSColor is not in an RGB colour space; convert it with usingColorSpace(_:) first")
        }
        return (r, g, b, a)
    }

    open var redComponent: CGFloat { _rgb.0 }
    open var greenComponent: CGFloat { _rgb.1 }
    open var blueComponent: CGFloat { _rgb.2 }

    open var whiteComponent: CGFloat {
        guard case .gray(_, let white, _) = _storage else {
            fatalError("this NSColor is not in a grey colour space; convert it with usingColorSpace(_:) first")
        }
        return white
    }

    open var alphaComponent: CGFloat {
        switch _storage {
        case .rgb(_, _, _, _, let alpha), .gray(_, _, let alpha): return alpha
        case .components(_, let values): return values.last ?? 1
        case .pattern: return 1
        case .catalog, .named, .dynamic: return _resolved().alphaComponent
        case .abstract: fatalError("NSColor() has no alpha component")
        }
    }

    open var hueComponent: CGFloat { _hsb.0 }
    open var saturationComponent: CGFloat { _hsb.1 }
    open var brightnessComponent: CGFloat { _hsb.2 }

    private var _hsb: (CGFloat, CGFloat, CGFloat) {
        let (r, g, b, _) = _rgb
        let high = max(r, g, b), low = min(r, g, b)
        let delta = high - low
        guard delta != 0 else { return (0, 0, high) }
        var hue: CGFloat
        if high == r {
            hue = (g - b) / delta
        } else if high == g {
            hue = 2 + (b - r) / delta
        } else {
            hue = 4 + (r - g) / delta
        }
        hue /= 6
        if hue < 0 { hue += 1 }
        return (hue, high == 0 ? 0 : delta / high, high)
    }

    open func getRed(_ red: UnsafeMutablePointer<CGFloat>?, green: UnsafeMutablePointer<CGFloat>?, blue: UnsafeMutablePointer<CGFloat>?, alpha: UnsafeMutablePointer<CGFloat>?) {
        let (r, g, b, a) = _rgb
        red?.pointee = r
        green?.pointee = g
        blue?.pointee = b
        alpha?.pointee = a
    }

    open func getWhite(_ white: UnsafeMutablePointer<CGFloat>?, alpha: UnsafeMutablePointer<CGFloat>?) {
        white?.pointee = whiteComponent
        alpha?.pointee = alphaComponent
    }

    open func getHue(_ hue: UnsafeMutablePointer<CGFloat>?, saturation: UnsafeMutablePointer<CGFloat>?, brightness: UnsafeMutablePointer<CGFloat>?, alpha: UnsafeMutablePointer<CGFloat>?) {
        let (h, s, b) = _hsb
        hue?.pointee = h
        saturation?.pointee = s
        brightness?.pointee = b
        alpha?.pointee = alphaComponent
    }

    /// The number of components, including alpha.
    open var numberOfComponents: Int { _componentValues.count }

    open func getComponents(_ components: UnsafeMutablePointer<CGFloat>) {
        for (index, value) in _componentValues.enumerated() { components[index] = value }
    }

    private var _componentValues: [CGFloat] {
        switch _storage {
        case .rgb(_, let r, let g, let b, let a): return [r, g, b, a]
        case .gray(_, let w, let a): return [w, a]
        case .components(_, let values): return values
        default: fatalError("only a component-based NSColor has components")
        }
    }

    open var patternImage: NSImage {
        guard case .pattern(let image) = _storage else { fatalError("this NSColor is not a pattern colour") }
        return image
    }

    // MARK: Deriving colours

    /// The system colour's values for the appearance in effect where it is
    /// used: the current drawing appearance (a view's, while it draws). See
    /// `_NSSystemColors` for the table.
    private func _resolved() -> NSColor {
        switch _storage {
        case .catalog(let name): return _NSSystemColors.resolve(name, in: NSAppearance.currentDrawing())
        case .named: unimplemented("a colour from an asset catalogue")
        case .dynamic(let provider): return provider.provider(NSAppearance.currentDrawing())._resolved()
        default: return self
        }
    }

    // Colour space conversion.
    //
    // There is no colour management here. Conversions use the sRGB
    // mathematics, on these approximations:
    //
    // - Generic ("calibrated") RGB and device RGB are taken to be sRGB.
    //   Device RGB is sRGB on macOS too; generic RGB is a slightly different
    //   space there, with a gamma of 1.8.
    // - The grey spaces are taken to have sRGB's transfer curve, so a grey
    //   is the RGB colour with three equal components. Their real curve is a
    //   gamma of 2.2, which sRGB's follows closely.
    // - Display P3 is converted exactly: it has sRGB's transfer curve and
    //   its own primaries.
    // - Adobe RGB and the CMYK spaces are not converted.

    private static let _sRGBLike: Set<NSColorSpace._Identity> = [.sRGB, .extendedSRGB, .deviceRGB, .genericRGB]
    private static let _extendedSpaces: Set<NSColorSpace._Identity> = [.extendedSRGB, .extendedGenericGamma22Gray]

    /// The colour as extended sRGB components, or nil when it has none
    /// (a pattern, `NSColor()`).
    var _extendedSRGB: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)? {
        switch _storage {
        case .pattern, .abstract:
            return nil
        case .catalog, .named, .dynamic:
            return _resolved()._extendedSRGB
        case .gray(_, let white, let alpha):
            return (white, white, white, alpha)
        case .rgb(let space, let r, let g, let b, let a):
            if NSColor._sRGBLike.contains(space._identity) { return (r, g, b, a) }
            if space._identity == .displayP3 {
                let (lr, lg, lb) = (NSColor._linear(r), NSColor._linear(g), NSColor._linear(b))
                return (NSColor._encoded(1.2249401 * lr - 0.2249404 * lg),
                        NSColor._encoded(-0.0420569 * lr + 1.0420571 * lg),
                        NSColor._encoded(-0.0196376 * lr - 0.0786361 * lg + 1.0982735 * lb), a)
            }
            unimplemented("conversion from the Adobe RGB colour space")
        case .components:
            unimplemented("conversion from a CMYK colour space")
        }
    }

    /// sRGB's transfer curve and its inverse, continued through zero so that
    /// extended-range components keep their sign.
    private static func _linear(_ value: CGFloat) -> CGFloat {
        let magnitude = Double(abs(value))
        let linear = magnitude <= 0.04045 ? magnitude / 12.92 : pow((magnitude + 0.055) / 1.055, 2.4)
        return CGFloat(value < 0 ? -linear : linear)
    }

    private static func _encoded(_ value: CGFloat) -> CGFloat {
        let magnitude = Double(abs(value))
        let encoded = magnitude <= 0.0031308 ? magnitude * 12.92 : 1.055 * pow(magnitude, 1 / 2.4) - 0.055
        return CGFloat(value < 0 ? -encoded : encoded)
    }

    /// The colour as the platform takes colours: straight sRGB.
    var _platformColor: PlatformColor {
        guard let (r, g, b, a) = _extendedSRGB else { unimplemented("drawing with a pattern colour") }
        return PlatformColor(red: Float(r), green: Float(g), blue: Float(b), alpha: Float(a))
    }

    /// The same colour in another colour space, or nil if it cannot be
    /// converted. See the note above for what "the same colour" means
    /// without colour management.
    open func usingColorSpace(_ space: NSColorSpace) -> NSColor? {
        switch _storage {
        case .pattern, .abstract: return nil
        case .rgb(let current, _, _, _, _), .gray(let current, _, _), .components(let current, _):
            if current == space { return self }
        case .catalog, .named, .dynamic: break
        }
        guard let (r, g, b, a) = _extendedSRGB else { return nil }
        // Leaving the extended range clips to the unit range.
        let keepsRange = NSColor._extendedSpaces.contains(space._identity)
        func fit(_ value: CGFloat) -> CGFloat { keepsRange ? value : min(1, max(0, value)) }
        switch space.colorSpaceModel {
        case .rgb:
            if NSColor._sRGBLike.contains(space._identity) { return NSColor(.rgb(space, fit(r), fit(g), fit(b), a)) }
            if space._identity == .displayP3 {
                let (lr, lg, lb) = (NSColor._linear(r), NSColor._linear(g), NSColor._linear(b))
                return NSColor(.rgb(space,
                                    fit(NSColor._encoded(0.8224621 * lr + 0.1775380 * lg)),
                                    fit(NSColor._encoded(0.0331941 * lr + 0.9668058 * lg)),
                                    fit(NSColor._encoded(0.0170827 * lr + 0.0723974 * lg + 0.9105199 * lb)), a))
            }
            unimplemented("conversion to the Adobe RGB colour space")
        case .gray:
            // One grey space to another keeps the white value.
            if case .gray(_, let white, _) = _storage { return NSColor(.gray(space, fit(white), a)) }
            // Luminance, computed in linear light with sRGB's weights.
            let luminance = 0.2126 * NSColor._linear(r) + 0.7152 * NSColor._linear(g) + 0.0722 * NSColor._linear(b)
            return NSColor(.gray(space, fit(NSColor._encoded(luminance)), a))
        default:
            unimplemented("conversion to a CMYK colour space")
        }
    }

    open func usingType(_ type: ColorType) -> NSColor? {
        if self.type == type { return self }
        guard type == .componentBased else { return nil }
        switch _storage {
        case .catalog, .named, .dynamic: return _resolved()
        default: return nil
        }
    }

    /// The colour with another opacity. A system or dynamic colour stays
    /// one: the result follows the appearance as the colour does.
    open func withAlphaComponent(_ alpha: CGFloat) -> NSColor {
        switch _storage {
        case .rgb(let space, let r, let g, let b, _): return NSColor(.rgb(space, r, g, b, alpha))
        case .gray(let space, let w, _): return NSColor(.gray(space, w, alpha))
        case .components(let space, let values): return NSColor(.components(space, Array(values.dropLast()) + [alpha]))
        case .catalog, .named, .dynamic:
            let base = self
            return NSColor(name: nil) { appearance in
                var resolved = base
                appearance.performAsCurrentDrawingAppearance { resolved = base._resolved() }
                return resolved.withAlphaComponent(alpha)
            }
        case .pattern, .abstract: return self
        }
    }

    /// A colour between this one and `color`: `fraction` 0 gives this colour
    /// and 1 gives `color`. Nil if either cannot be converted to RGB.
    ///
    /// Both colours are converted to RGB and their components, alpha among
    /// them, are mixed in proportion. The result is in the generic
    /// ("calibrated") RGB space, as AppKit's is.
    open func blended(withFraction fraction: CGFloat, of color: NSColor) -> NSColor? {
        guard let (r1, g1, b1, a1) = _extendedSRGB, let (r2, g2, b2, a2) = color._extendedSRGB else { return nil }
        let t = min(1, max(0, fraction))
        func mix(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * t }
        return NSColor(.rgb(.genericRGB, mix(r1, r2), mix(g1, g2), mix(b1, b2), mix(a1, a2)))
    }

    open func highlight(withLevel val: CGFloat) -> NSColor? { blended(withFraction: val, of: .white) }
    open func shadow(withLevel val: CGFloat) -> NSColor? { blended(withFraction: val, of: .black) }
    open func withSystemEffect(_ systemEffect: SystemEffect) -> NSColor { unimplemented() }

    public enum SystemEffect: Int, Sendable {
        case none = 0
        case pressed = 1
        case deepPressed = 2
        case disabled = 3
        case rollover = 4
    }

    /// The colour as a Core Graphics colour in the same colour space. A
    /// system colour is resolved against the current appearance first.
    open var cgColor: CGColor {
        switch _storage {
        case .rgb(let space, let r, let g, let b, let a):
            return NSColor._cgColor(space, [r, g, b, a])
        case .gray(let space, let white, let alpha):
            return NSColor._cgColor(space, [white, alpha])
        case .components(let space, let values):
            return NSColor._cgColor(space, values)
        case .catalog, .named, .dynamic:
            return _resolved().cgColor
        case .pattern, .abstract:
            unimplemented("the Core Graphics colour of a pattern colour")
        }
    }

    private static func _cgColor(_ space: NSColorSpace, _ components: [CGFloat]) -> CGColor {
        guard let cgSpace = space.cgColorSpace, let color = CGColor(colorSpace: cgSpace, components: components) else {
            unimplemented("a Core Graphics colour in this colour space")
        }
        return color
    }

    // MARK: Drawing
    //
    // These set the colours of the current graphics context: its CGContext's
    // in a bitmap context, its recorder's in a view's. With no context they
    // do nothing, as on macOS.

    /// Makes this the fill and stroke colour of the current graphics context.
    open func set() {
        setFill()
        setStroke()
    }

    open func setFill() {
        if let (context, _) = NSGraphicsContext._drawingCG { return context.setFillColor(cgColor) }
        guard let (recorder, _) = NSGraphicsContext._recording else { return }
        recorder.state.fill = _platformColor
    }

    open func setStroke() {
        if let (context, _) = NSGraphicsContext._drawingCG { return context.setStrokeColor(cgColor) }
        guard let (recorder, _) = NSGraphicsContext._recording else { return }
        recorder.state.stroke = _platformColor
    }

    // MARK: Comparing

    open func copy(with zone: NSZone? = nil) -> Any { self }

    open override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? NSColor else { return false }
        if other === self { return true }
        switch (_storage, other._storage) {
        case (.rgb(let s1, let r1, let g1, let b1, let a1), .rgb(let s2, let r2, let g2, let b2, let a2)):
            return s1 == s2 && r1 == r2 && g1 == g2 && b1 == b2 && a1 == a2
        case (.gray(let s1, let w1, let a1), .gray(let s2, let w2, let a2)):
            return s1 == s2 && w1 == w2 && a1 == a2
        case (.components(let s1, let v1), .components(let s2, let v2)):
            return s1 == s2 && v1 == v2
        case (.catalog(let n1), .catalog(let n2)):
            return n1 == n2
        case (.named(let n1, let b1), .named(let n2, let b2)):
            return n1 == n2 && b1 == b2
        case (.pattern(let i1), .pattern(let i2)):
            return i1 === i2
        case (.dynamic(let p1), .dynamic(let p2)):
            // A provider cannot be compared, so the same provider is equal,
            // and so are two with the same name.
            return p1 === p2 || (p1.name != nil && p1.name == p2.name)
        default:
            return false
        }
    }

    open override var hash: Int {
        var hasher = Hasher()
        switch _storage {
        case .rgb(let space, let r, let g, let b, let a):
            hasher.combine(space)
            hasher.combine(r); hasher.combine(g); hasher.combine(b); hasher.combine(a)
        case .gray(let space, let w, let a):
            hasher.combine(space)
            hasher.combine(w); hasher.combine(a)
        case .components(let space, let values):
            hasher.combine(space)
            hasher.combine(values)
        case .catalog(let name), .named(let name, _):
            hasher.combine(name)
        case .pattern(let image):
            hasher.combine(ObjectIdentifier(image))
        case .abstract:
            hasher.combine(0)
        case .dynamic(let provider):
            if let name = provider.name { hasher.combine(name) } else { hasher.combine(ObjectIdentifier(provider)) }
        }
        return hasher.finalize()
    }
}

/// The provider of a dynamic colour, shared by the colours copied from it.
final class _NSDynamicColorProvider: @unchecked Sendable {
    let name: NSColor.Name?
    let provider: @Sendable (NSAppearance) -> NSColor

    init(name: NSColor.Name?, provider: @escaping @Sendable (NSAppearance) -> NSColor) {
        self.name = name
        self.provider = provider
    }
}

// MARK: System colours

/// The values of the system colours, light and dark.
///
/// The `system…` colours are the macOS values of the colour table in Apple's
/// Human Interface Guidelines. Apple publishes no values for the semantic
/// colours (labels, backgrounds, selection, separators); those here are the
/// ones macOS shows, to the nearest unit, and are this layer's choice. The
/// high-contrast appearances use the values of the light or dark one they
/// belong to. The accent colour is the platform's, and the colours macOS
/// derives from it (keyboard focus, selected content) are derived from the
/// platform's in the same way.
enum _NSSystemColors {
    /// Red, green and blue from 0 to 255, and alpha from 0 to 1.
    typealias Value = (red: Double, green: Double, blue: Double, alpha: Double)

    private static func gray(_ level: Double, _ alpha: Double = 1) -> Value { (level, level, level, alpha) }
    private static func rgb(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double = 1) -> Value {
        (red, green, blue, alpha)
    }

    /// Light value, dark value, by catalogue name.
    static let table: [String: (light: Value, dark: Value)] = [
        "labelColor": (gray(0, 0.85), gray(255, 0.85)),
        "secondaryLabelColor": (gray(0, 0.5), gray(255, 0.55)),
        "tertiaryLabelColor": (gray(0, 0.26), gray(255, 0.25)),
        "quaternaryLabelColor": (gray(0, 0.1), gray(255, 0.1)),
        "textColor": (gray(0), gray(255)),
        "placeholderTextColor": (gray(0, 0.25), gray(255, 0.25)),
        "selectedTextColor": (gray(0), gray(255)),
        "textBackgroundColor": (gray(255), gray(30)),
        "selectedTextBackgroundColor": (rgb(179, 215, 255), rgb(63, 99, 139)),
        "unemphasizedSelectedTextColor": (gray(0), gray(255)),
        "unemphasizedSelectedTextBackgroundColor": (gray(220), gray(70)),
        "linkColor": (rgb(0, 104, 218), rgb(65, 156, 255)),
        "separatorColor": (gray(0, 0.1), gray(255, 0.1)),
        "gridColor": (gray(230), gray(26)),
        "unemphasizedSelectedContentBackgroundColor": (gray(220), gray(70)),
        "alternateSelectedControlTextColor": (gray(255), gray(255)),
        "alternatingEvenContentBackgroundColor": (gray(255), gray(30)),
        "alternatingOddContentBackgroundColor": (gray(244), gray(255, 0.05)),
        "windowBackgroundColor": (gray(236), gray(50)),
        "underPageBackgroundColor": (gray(150), gray(40)),
        "controlBackgroundColor": (gray(255), gray(30)),
        "controlColor": (gray(255), gray(255, 0.25)),
        "controlTextColor": (gray(0, 0.85), gray(255, 0.85)),
        "disabledControlTextColor": (gray(0, 0.25), gray(255, 0.25)),
        "selectedControlColor": (rgb(179, 215, 255), rgb(63, 99, 139)),
        "selectedControlTextColor": (gray(0, 0.85), gray(255, 0.85)),
        "windowFrameTextColor": (gray(0, 0.85), gray(255, 0.85)),
        "headerTextColor": (gray(0, 0.85), gray(255)),
        "shadowColor": (gray(0), gray(0)),
        "highlightColor": (gray(255), gray(180)),
        "systemRedColor": (rgb(255, 59, 48), rgb(255, 69, 58)),
        "systemOrangeColor": (rgb(255, 149, 0), rgb(255, 159, 10)),
        "systemYellowColor": (rgb(255, 204, 0), rgb(255, 214, 10)),
        "systemGreenColor": (rgb(40, 205, 65), rgb(50, 215, 75)),
        "systemMintColor": (rgb(0, 199, 190), rgb(102, 212, 207)),
        "systemTealColor": (rgb(89, 173, 196), rgb(106, 196, 220)),
        "systemCyanColor": (rgb(85, 190, 240), rgb(90, 200, 245)),
        "systemBlueColor": (rgb(0, 122, 255), rgb(10, 132, 255)),
        "systemIndigoColor": (rgb(88, 86, 214), rgb(94, 92, 230)),
        "systemPurpleColor": (rgb(175, 82, 222), rgb(191, 90, 242)),
        "systemPinkColor": (rgb(255, 45, 85), rgb(255, 55, 95)),
        "systemBrownColor": (rgb(162, 132, 94), rgb(172, 142, 104)),
        "systemGrayColor": (rgb(142, 142, 147), rgb(152, 152, 157)),
    ]

    /// The colours that follow the accent colour, as the accent with this alpha.
    static let accentDerived: [String: Double] = [
        "controlAccentColor": 1,
        "selectedContentBackgroundColor": 1,
        "keyboardFocusIndicatorColor": 0.5,
    ]

    /// A system colour's value in an appearance, as an sRGB colour.
    static func resolve(_ name: String, in appearance: NSAppearance) -> NSColor {
        if let alpha = accentDerived[name] {
            let accent = _onMain { Platform.current.appearance.accent }
            return NSColor(srgbRed: CGFloat(accent.red), green: CGFloat(accent.green), blue: CGFloat(accent.blue),
                           alpha: CGFloat(Double(accent.alpha) * alpha))
        }
        guard let values = table[name] else { unimplemented("a system colour that has no values in the table") }
        let value = appearance._isDark ? values.dark : values.light
        return NSColor(srgbRed: CGFloat(value.red / 255), green: CGFloat(value.green / 255), blue: CGFloat(value.blue / 255),
                       alpha: CGFloat(value.alpha))
    }
}
