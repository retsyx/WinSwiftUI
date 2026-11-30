import ShimSupport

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
    open var cgColorSpace: CGColorSpace? { unimplemented() }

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
    }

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

    public convenience init?(cgColor: CGColor) { unimplemented() }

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
    public static let keyboardFocusIndicatorColor = NSColor(.catalog("keyboardFocusIndicatorColor"))
    public static let linkColor = NSColor(.catalog("linkColor"))
    public static let separatorColor = NSColor(.catalog("separatorColor"))
    public static let gridColor = NSColor(.catalog("gridColor"))
    public static let selectedContentBackgroundColor = NSColor(.catalog("selectedContentBackgroundColor"))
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
        case .catalog, .named: return .catalog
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
        case .catalog, .named: return _resolved().alphaComponent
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

    /// The system colour's values for the current appearance.
    private func _resolved() -> NSColor { unimplemented("resolving a system colour against the appearance") }

    /// The same colour in another colour space, or nil if it cannot be
    /// converted.
    ///
    /// Only conversions that leave the component values unchanged are done
    /// here: to the colour's own space, and between sRGB, extended sRGB and
    /// device RGB, which macOS treats as sRGB. The others need colour
    /// management.
    open func usingColorSpace(_ space: NSColorSpace) -> NSColor? {
        switch _storage {
        case .pattern, .abstract:
            return nil
        case .catalog, .named:
            return _resolved().usingColorSpace(space)
        case .rgb(let current, let r, let g, let b, let a):
            if current == space { return self }
            let sRGBFamily: Set<NSColorSpace._Identity> = [.sRGB, .extendedSRGB, .deviceRGB]
            guard sRGBFamily.contains(current._identity), sRGBFamily.contains(space._identity) else {
                unimplemented("colour space conversion")
            }
            if space._identity == .extendedSRGB || current._identity != .extendedSRGB {
                return NSColor(.rgb(space, r, g, b, a))
            }
            // Leaving the extended space clips to the unit range.
            func clip(_ value: CGFloat) -> CGFloat { min(1, max(0, value)) }
            return NSColor(.rgb(space, clip(r), clip(g), clip(b), a))
        case .gray(let current, _, _):
            if current == space { return self }
            unimplemented("colour space conversion")
        case .components(let current, _):
            if current == space { return self }
            unimplemented("colour space conversion")
        }
    }

    open func usingType(_ type: ColorType) -> NSColor? {
        if self.type == type { return self }
        guard type == .componentBased else { return nil }
        switch _storage {
        case .catalog, .named: return _resolved()
        default: return nil
        }
    }

    open func withAlphaComponent(_ alpha: CGFloat) -> NSColor {
        switch _storage {
        case .rgb(let space, let r, let g, let b, _): return NSColor(.rgb(space, r, g, b, alpha))
        case .gray(let space, let w, _): return NSColor(.gray(space, w, alpha))
        case .components(let space, let values): return NSColor(.components(space, Array(values.dropLast()) + [alpha]))
        case .catalog, .named: return _resolved().withAlphaComponent(alpha)
        case .pattern, .abstract: return self
        }
    }

    /// A colour between this one and `color`: `fraction` 0 gives this colour
    /// and 1 gives `color`. Nil if either cannot be converted to RGB.
    open func blended(withFraction fraction: CGFloat, of color: NSColor) -> NSColor? {
        unimplemented()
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

    open var cgColor: CGColor { unimplemented() }

    // MARK: Drawing

    /// Makes this the fill and stroke colour of the current graphics context.
    open func set() { unimplemented() }
    open func setFill() { unimplemented() }
    open func setStroke() { unimplemented() }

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
        }
        return hasher.finalize()
    }
}
