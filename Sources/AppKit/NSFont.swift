import ShimSupport

/// A font: a typeface at a point size. Immutable.
///
/// What a font was asked to be is stored here. Which face the system resolves
/// it to, and its metrics, come from the platform's text engine.
open class NSFont: NSObject, NSCopying, @unchecked Sendable {
    /// How heavy a font's strokes are, from -1 to 1 with regular at 0.
    public struct Weight: RawRepresentable, Hashable, Sendable {
        public var rawValue: CGFloat
        public init(_ rawValue: CGFloat) { self.rawValue = rawValue }
        public init(rawValue: CGFloat) { self.rawValue = rawValue }

        public static let ultraLight = Weight(-0.8)
        public static let thin = Weight(-0.6)
        public static let light = Weight(-0.4)
        public static let regular = Weight(0)
        public static let medium = Weight(0.23)
        public static let semibold = Weight(0.3)
        public static let bold = Weight(0.4)
        public static let heavy = Weight(0.56)
        public static let black = Weight(0.62)
    }

    /// A role that text plays, which the system maps to a font.
    public struct TextStyle: RawRepresentable, Hashable, Sendable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let largeTitle = TextStyle(rawValue: "NSFontTextStyleLargeTitle")
        public static let title1 = TextStyle(rawValue: "NSFontTextStyleTitle1")
        public static let title2 = TextStyle(rawValue: "NSFontTextStyleTitle2")
        public static let title3 = TextStyle(rawValue: "NSFontTextStyleTitle3")
        public static let headline = TextStyle(rawValue: "NSFontTextStyleHeadline")
        public static let subheadline = TextStyle(rawValue: "NSFontTextStyleSubheadline")
        public static let body = TextStyle(rawValue: "NSFontTextStyleBody")
        public static let callout = TextStyle(rawValue: "NSFontTextStyleCallout")
        public static let footnote = TextStyle(rawValue: "NSFontTextStyleFootnote")
        public static let caption1 = TextStyle(rawValue: "NSFontTextStyleCaption1")
        public static let caption2 = TextStyle(rawValue: "NSFontTextStyleCaption2")
    }

    public struct TextStyleOptionKey: RawRepresentable, Hashable, Sendable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
    }

    /// Which typeface a font names.
    public enum _Face: Hashable, Sendable {
        /// The system interface font.
        case system
        /// The system font with fixed-width digits.
        case systemMonospacedDigit
        /// The system's fixed-width font.
        case systemMonospaced
        /// A font named by its PostScript or full name.
        case named(String)
    }

    /// Core Foundation's type word (`_wsuCFTypeInfo`): it must stay the first
    /// stored property, so that values of attributes compare.
    let _cfTypeInfo = _wsuCFTypeInfo

    public let _face: _Face
    public let _weight: Weight
    public let pointSize: CGFloat
    /// The face's italic, which a font descriptor's italic trait asks for.
    public let _isItalic: Bool

    init(face: _Face, size: CGFloat, weight: Weight, italic: Bool = false) {
        _face = face
        pointSize = size
        _weight = weight
        _isItalic = italic
        super.init()
    }

    /// The font with the given PostScript or full name, or nil if no such
    /// font is installed.
    public convenience init?(name fontName: String, size fontSize: CGFloat) { unimplemented() }

    // MARK: System fonts

    /// The size of the standard system font.
    open class var systemFontSize: CGFloat { 13 }
    open class var smallSystemFontSize: CGFloat { 11 }
    open class var labelFontSize: CGFloat { 10 }

    open class func systemFontSize(for controlSize: NSControl.ControlSize) -> CGFloat {
        switch controlSize {
        case .regular, .large: return 13
        case .small: return 11
        case .mini: return 9
        }
    }

    private static func _size(_ fontSize: CGFloat) -> CGFloat { fontSize > 0 ? fontSize : 13 }

    /// The system font. A size of zero or less means the standard size.
    open class func systemFont(ofSize fontSize: CGFloat) -> NSFont {
        NSFont(face: .system, size: _size(fontSize), weight: .regular)
    }

    open class func systemFont(ofSize fontSize: CGFloat, weight: Weight) -> NSFont {
        NSFont(face: .system, size: _size(fontSize), weight: weight)
    }

    open class func boldSystemFont(ofSize fontSize: CGFloat) -> NSFont {
        NSFont(face: .system, size: _size(fontSize), weight: .bold)
    }

    open class func monospacedDigitSystemFont(ofSize fontSize: CGFloat, weight: Weight) -> NSFont {
        NSFont(face: .systemMonospacedDigit, size: _size(fontSize), weight: weight)
    }

    open class func monospacedSystemFont(ofSize fontSize: CGFloat, weight: Weight) -> NSFont {
        NSFont(face: .systemMonospaced, size: _size(fontSize), weight: weight)
    }

    open class func labelFont(ofSize fontSize: CGFloat) -> NSFont {
        NSFont(face: .system, size: fontSize > 0 ? fontSize : 10, weight: .regular)
    }

    open class func messageFont(ofSize fontSize: CGFloat) -> NSFont { systemFont(ofSize: fontSize) }
    open class func menuFont(ofSize fontSize: CGFloat) -> NSFont { systemFont(ofSize: fontSize) }
    open class func controlContentFont(ofSize fontSize: CGFloat) -> NSFont { systemFont(ofSize: fontSize) }
    open class func titleBarFont(ofSize fontSize: CGFloat) -> NSFont { boldSystemFont(ofSize: fontSize) }
    open class func toolTipsFont(ofSize fontSize: CGFloat) -> NSFont { systemFont(ofSize: fontSize > 0 ? fontSize : 11) }
    /// The font of text under the user's control: the system font, at 12
    /// points for a size of 0 or less, as a Mac's default.
    open class func userFont(ofSize fontSize: CGFloat) -> NSFont? { systemFont(ofSize: fontSize > 0 ? fontSize : 12) }
    /// Its fixed-pitch counterpart: the monospaced system font, at 11 points
    /// for a size of 0 or less, as a Mac's default.
    open class func userFixedPitchFont(ofSize fontSize: CGFloat) -> NSFont? {
        monospacedSystemFont(ofSize: fontSize > 0 ? fontSize : 11, weight: .regular)
    }

    open class func preferredFont(forTextStyle style: TextStyle, options: [TextStyleOptionKey: Any] = [:]) -> NSFont {
        unimplemented()
    }

    // MARK: Inspecting a font

    open var fontName: String { unimplemented() }
    open var familyName: String? { unimplemented() }
    open var displayName: String? { unimplemented() }
    // The ascender, descender and leading are those of a line of the font as
    // the layer lays text out (Core Graphics's text engine, which TextKit's
    // lines come from), so that a line of the font is ascender − descender +
    // leading high and its baseline is the ascender below its top, as on a
    // Mac. The engine's descent takes in the font's line gap, so the leading
    // is zero. The other metrics are the platform's for the face it resolves
    // the font to.

    open var ascender: CGFloat { CGContext.textLineMetrics(cgTextFont).ascent }
    /// The distance the font reaches below the baseline, as a negative number.
    open var descender: CGFloat { -CGContext.textLineMetrics(cgTextFont).descent }
    open var leading: CGFloat { 0 }
    open var capHeight: CGFloat { CGFloat(_platformMetrics.capHeight) }
    open var xHeight: CGFloat { CGFloat(_platformMetrics.xHeight) }
    open var underlinePosition: CGFloat { unimplemented() }
    open var underlineThickness: CGFloat { unimplemented() }
    open var boundingRectForFont: NSRect { unimplemented() }

    open var isFixedPitch: Bool {
        switch _face {
        case .systemMonospaced: return true
        case .system, .systemMonospacedDigit: return false
        case .named: unimplemented()
        }
    }

    /// The same face at another size.
    open func withSize(_ fontSize: CGFloat) -> NSFont {
        NSFont(face: _face, size: fontSize, weight: _weight, italic: _isItalic)
    }

    // MARK: Drawing

    /// Makes this the font of the current graphics context.
    open func set() { unimplemented() }

    // MARK: Comparing

    open func copy(with zone: NSZone? = nil) -> Any { self }

    open override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? NSFont else { return false }
        return other._face == _face && other._weight == _weight && other.pointSize == pointSize
            && other._isItalic == _isItalic
    }

    open override var hash: Int {
        var hasher = Hasher()
        hasher.combine(_face)
        hasher.combine(_weight)
        hasher.combine(pointSize)
        hasher.combine(_isItalic)
        return hasher.finalize()
    }
}
