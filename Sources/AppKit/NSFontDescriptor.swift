import ShimSupport

/// A description of a font by its attributes: family, size, traits.
///
/// A font's descriptor describes it as `NSFont` keeps fonts: the system
/// font, its monospaced form, or a family by name, at a weight, upright or
/// italic. `NSFont(descriptor:size:)` makes the font such a description
/// names. The system fonts' families have the names AppKit gives them.
open class NSFontDescriptor: NSObject, NSCopying, @unchecked Sendable {
    public struct AttributeName: RawRepresentable, Hashable, Sendable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public init(_ rawValue: String) { self.rawValue = rawValue }

        public static let family = AttributeName("NSFontFamilyAttribute")
        public static let name = AttributeName("NSFontNameAttribute")
        public static let face = AttributeName("NSFontFaceAttribute")
        public static let size = AttributeName("NSFontSizeAttribute")
        public static let visibleName = AttributeName("NSFontVisibleNameAttribute")
        public static let matrix = AttributeName("NSFontMatrixAttribute")
        public static let variation = AttributeName("NSFontVariationAttribute")
        public static let characterSet = AttributeName("NSFontCharacterSetAttribute")
        public static let cascadeList = AttributeName("NSFontCascadeListAttribute")
        public static let traits = AttributeName("NSFontTraitsAttribute")
        public static let fixedAdvance = AttributeName("NSFontFixedAdvanceAttribute")
        public static let featureSettings = AttributeName("NSFontFeatureSettingsAttribute")
    }

    /// The keys of the dictionary that is the `.traits` attribute.
    public struct TraitKey: RawRepresentable, Hashable, Sendable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public init(_ rawValue: String) { self.rawValue = rawValue }

        /// The symbolic traits, as an `NSNumber` of their raw value.
        public static let symbolic = TraitKey("NSCTFontSymbolicTrait")
        /// The weight, from -1 to 1 with regular at 0, as `NSFont.Weight`'s.
        public static let weight = TraitKey("NSCTFontWeightTrait")
        public static let width = TraitKey("NSCTFontProportionTrait")
        public static let slant = TraitKey("NSCTFontSlantTrait")
    }

    /// A font's stylistic qualities.
    public struct SymbolicTraits: OptionSet, Hashable, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        public static let italic = SymbolicTraits(rawValue: 1 << 0)
        public static let bold = SymbolicTraits(rawValue: 1 << 1)
        public static let expanded = SymbolicTraits(rawValue: 1 << 5)
        public static let condensed = SymbolicTraits(rawValue: 1 << 6)
        public static let monoSpace = SymbolicTraits(rawValue: 1 << 10)
        public static let vertical = SymbolicTraits(rawValue: 1 << 11)
        public static let uiOptimized = SymbolicTraits(rawValue: 1 << 12)
        public static let tightLeading = SymbolicTraits(rawValue: 1 << 15)
        public static let looseLeading = SymbolicTraits(rawValue: 1 << 16)
    }

    /// The system font's designs.
    public struct SystemDesign: RawRepresentable, Hashable, Sendable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let `default` = SystemDesign(rawValue: "NSCTFontUIFontDesignDefault")
        public static let serif = SystemDesign(rawValue: "NSCTFontUIFontDesignSerif")
        public static let monospaced = SystemDesign(rawValue: "NSCTFontUIFontDesignMonospaced")
        public static let rounded = SystemDesign(rawValue: "NSCTFontUIFontDesignRounded")
    }

    /// The families AppKit gives its system fonts.
    static let _systemFamily = ".AppleSystemUIFont"
    static let _monospacedSystemFamily = ".AppleSystemUIFontMonospaced"

    public let fontAttributes: [AttributeName: Any]

    public init(fontAttributes attributes: [AttributeName: Any]? = nil) {
        fontAttributes = attributes ?? [:]
        super.init()
    }

    /// A descriptor of the font with a PostScript or family name, at a size.
    public convenience init(name fontName: String, size: CGFloat) {
        self.init(fontAttributes: [.name: fontName, .size: NSNumber(value: Double(size))])
    }

    public convenience init(name fontName: String, matrix: AffineTransform) {
        self.init(fontAttributes: [.name: fontName, .matrix: matrix])
    }

    /// The value of an attribute.
    open func object(forKey attribute: AttributeName) -> Any? { fontAttributes[attribute] }

    /// The size, or zero when the descriptor names none.
    open var pointSize: CGFloat {
        (fontAttributes[.size] as? NSNumber).map { CGFloat($0.doubleValue) } ?? (fontAttributes[.size] as? CGFloat) ?? 0
    }

    open var postscriptName: String? { fontAttributes[.name] as? String }

    open var matrix: AffineTransform? { fontAttributes[.matrix] as? AffineTransform }

    var _traits: [TraitKey: Any] { fontAttributes[.traits] as? [TraitKey: Any] ?? [:] }

    open var symbolicTraits: SymbolicTraits {
        let value = _traits[.symbolic]
        if let number = value as? NSNumber { return SymbolicTraits(rawValue: number.uint32Value) }
        if let traits = value as? SymbolicTraits { return traits }
        return []
    }

    /// The weight the traits give, if they give one.
    var _weight: NSFont.Weight? {
        let value = _traits[.weight]
        if let number = value as? NSNumber { return NSFont.Weight(CGFloat(number.doubleValue)) }
        if let weight = value as? NSFont.Weight { return weight }
        if let weight = value as? CGFloat { return NSFont.Weight(weight) }
        return nil
    }

    // MARK: Deriving descriptors

    open func addingAttributes(_ attributes: [AttributeName: Any]) -> NSFontDescriptor {
        NSFontDescriptor(fontAttributes: fontAttributes.merging(attributes) { $1 })
    }

    open func withSize(_ newPointSize: CGFloat) -> NSFontDescriptor {
        addingAttributes([.size: NSNumber(value: Double(newPointSize))])
    }

    open func withMatrix(_ matrix: AffineTransform) -> NSFontDescriptor {
        addingAttributes([.matrix: matrix])
    }

    /// The same description in another family: its name, which picks a
    /// face, goes.
    open func withFamily(_ newFamily: String) -> NSFontDescriptor {
        var attributes = fontAttributes
        attributes[.name] = nil
        attributes[.face] = nil
        attributes[.family] = newFamily
        return NSFontDescriptor(fontAttributes: attributes)
    }

    open func withFace(_ newFace: String) -> NSFontDescriptor {
        addingAttributes([.face: newFace])
    }

    /// The same description with these symbolic traits in place of its
    /// own. Bold asks for at least the bold weight, and not bold for at
    /// most the medium one.
    open func withSymbolicTraits(_ symbolicTraits: SymbolicTraits) -> NSFontDescriptor {
        var traits = _traits
        traits[.symbolic] = NSNumber(value: symbolicTraits.rawValue)
        let weight = _weight?.rawValue ?? NSFont.Weight.regular.rawValue
        if symbolicTraits.contains(.bold), weight < NSFont.Weight.bold.rawValue {
            traits[.weight] = NSNumber(value: Double(NSFont.Weight.bold.rawValue))
        } else if !symbolicTraits.contains(.bold), weight >= NSFont.Weight.semibold.rawValue {
            traits[.weight] = NSNumber(value: Double(NSFont.Weight.regular.rawValue))
        }
        var attributes = fontAttributes
        attributes[.traits] = traits
        // A face name picks a face with its own traits.
        attributes[.name] = nil
        attributes[.face] = nil
        if symbolicTraits.contains(.monoSpace), fontAttributes[.family] as? String == Self._systemFamily {
            attributes[.family] = Self._monospacedSystemFamily
        }
        return NSFontDescriptor(fontAttributes: attributes)
    }

    /// The system font in another design; nil for a descriptor of another font.
    open func withDesign(_ design: SystemDesign) -> NSFontDescriptor? {
        guard let family = fontAttributes[.family] as? String,
              family == Self._systemFamily || family == Self._monospacedSystemFamily else { return nil }
        switch design {
        case .monospaced: return addingAttributes([.family: Self._monospacedSystemFamily])
        case .default: return addingAttributes([.family: Self._systemFamily])
        default: return nil
        }
    }

    open func copy(with zone: NSZone? = nil) -> Any { self }

    /// Descriptors are equal when they describe the same font: family,
    /// name, size, traits and weight.
    open override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? NSFontDescriptor else { return false }
        return fontAttributes[.family] as? String == other.fontAttributes[.family] as? String
            && postscriptName == other.postscriptName && pointSize == other.pointSize
            && symbolicTraits == other.symbolicTraits && _weight == other._weight
    }

    open override var hash: Int {
        var hasher = Hasher()
        hasher.combine(fontAttributes[.family] as? String)
        hasher.combine(pointSize)
        hasher.combine(symbolicTraits)
        return hasher.finalize()
    }
}

extension NSFont {
    /// The font's descriptor: its family, size, weight and traits.
    public var fontDescriptor: NSFontDescriptor {
        var traits: NSFontDescriptor.SymbolicTraits = []
        if _weight.rawValue >= Weight.semibold.rawValue { traits.insert(.bold) }
        if _isItalic { traits.insert(.italic) }
        let family: String
        switch _face {
        case .system, .systemMonospacedDigit: family = NSFontDescriptor._systemFamily
        case .systemMonospaced:
            family = NSFontDescriptor._monospacedSystemFamily
            traits.insert(.monoSpace)
        case .named(let name): family = name
        }
        var attributes: [NSFontDescriptor.AttributeName: Any] = [
            .family: family,
            .size: NSNumber(value: Double(pointSize)),
            .traits: [NSFontDescriptor.TraitKey.symbolic: NSNumber(value: traits.rawValue),
                      NSFontDescriptor.TraitKey.weight: NSNumber(value: Double(_weight.rawValue))],
        ]
        if _face == .systemMonospacedDigit {
            attributes[.featureSettings] = [["CTFeatureTypeIdentifier": 6, "CTFeatureSelectorIdentifier": 0]]
        }
        return NSFontDescriptor(fontAttributes: attributes)
    }

    /// The font a descriptor describes, at `fontSize`, or at the
    /// descriptor's size when that is zero. The system families give the
    /// system fonts; any other family or name, the font of that name.
    public convenience init?(descriptor fontDescriptor: NSFontDescriptor, size fontSize: CGFloat) {
        let size = fontSize > 0 ? fontSize : (fontDescriptor.pointSize > 0 ? fontDescriptor.pointSize : NSFont.systemFontSize)
        let traits = fontDescriptor.symbolicTraits
        var weight = fontDescriptor._weight ?? .regular
        if traits.contains(.bold), weight.rawValue < Weight.bold.rawValue { weight = .bold }
        let family = fontDescriptor.fontAttributes[.family] as? String
        let name = fontDescriptor.postscriptName
        let face: _Face
        switch family ?? name {
        case NSFontDescriptor._monospacedSystemFamily?:
            face = .systemMonospaced
        case NSFontDescriptor._systemFamily?, nil:
            let digits = fontDescriptor.fontAttributes[.featureSettings] != nil
            face = traits.contains(.monoSpace) ? .systemMonospaced : (digits ? .systemMonospacedDigit : .system)
        case let named?:
            face = .named(named)
        }
        self.init(face: face, size: size, weight: weight, italic: traits.contains(.italic))
    }
}
