import Foundation

/// A description of a font: a text style, a system font of a size, or a named
/// font, with adjustments. The platform font is chosen when text is drawn.
public struct Font: Hashable, Sendable {
    /// The weight of a font's strokes.
    public struct Weight: Hashable, Sendable {
        /// The weight on the scale from -1 (lightest) to 1 (heaviest), with 0 regular.
        internal let _value: CGFloat

        public static let ultraLight = Weight(_value: -0.8)
        public static let thin = Weight(_value: -0.6)
        public static let light = Weight(_value: -0.4)
        public static let regular = Weight(_value: 0)
        public static let medium = Weight(_value: 0.23)
        public static let semibold = Weight(_value: 0.3)
        public static let bold = Weight(_value: 0.4)
        public static let heavy = Weight(_value: 0.56)
        public static let black = Weight(_value: 0.62)
    }

    /// The width of a font's characters.
    public struct Width: Hashable, Sendable {
        public var value: CGFloat
        public init(_ value: CGFloat) { self.value = value }

        public static let compressed = Width(-0.2)
        public static let condensed = Width(-0.1)
        public static let standard = Width(0)
        public static let expanded = Width(0.2)
    }

    /// The typeface family of a system font.
    public enum Design: Hashable, Sendable {
        case `default`, serif, rounded, monospaced
    }

    /// A semantic use of text, with a size that follows the user's settings.
    public enum TextStyle: Hashable, CaseIterable, Sendable {
        case largeTitle, title, title2, title3, headline, subheadline, body, callout, footnote, caption, caption2
    }

    /// The spacing between lines.
    public enum Leading: Hashable, Sendable {
        case standard, tight, loose
    }

    internal enum Base: Hashable, Sendable {
        case textStyle(TextStyle, design: Design?, weight: Weight?)
        case system(size: CGFloat, weight: Weight?, design: Design?)
        case custom(name: String, size: CGFloat, relativeTo: TextStyle?, fixed: Bool)
    }

    internal enum Adjustment: Hashable, Sendable {
        case italic, smallCaps, lowercaseSmallCaps, uppercaseSmallCaps, monospacedDigit, monospaced, bold
        case weight(Weight)
        case width(Width)
        case leading(Leading)
    }

    internal var _base: Base
    internal var _adjustments: [Adjustment] = []

    internal init(_ base: Base) { _base = base }

    public static let largeTitle = Font.system(.largeTitle)
    public static let title = Font.system(.title)
    public static let title2 = Font.system(.title2)
    public static let title3 = Font.system(.title3)
    public static let headline = Font.system(.headline)
    public static let subheadline = Font.system(.subheadline)
    public static let body = Font.system(.body)
    public static let callout = Font.system(.callout)
    public static let footnote = Font.system(.footnote)
    public static let caption = Font.system(.caption)
    public static let caption2 = Font.system(.caption2)

    /// The system font for a text style.
    public static func system(_ style: TextStyle, design: Design? = nil, weight: Weight? = nil) -> Font {
        Font(.textStyle(style, design: design, weight: weight))
    }

    /// The system font at a fixed size.
    public static func system(size: CGFloat, weight: Weight? = nil, design: Design? = nil) -> Font {
        Font(.system(size: size, weight: weight, design: design))
    }

    /// A named font that scales with the body text style.
    public static func custom(_ name: String, size: CGFloat) -> Font {
        Font(.custom(name: name, size: size, relativeTo: .body, fixed: false))
    }

    /// A named font that scales with a text style.
    public static func custom(_ name: String, size: CGFloat, relativeTo textStyle: TextStyle) -> Font {
        Font(.custom(name: name, size: size, relativeTo: textStyle, fixed: false))
    }

    /// A named font at a size that does not scale.
    public static func custom(_ name: String, fixedSize: CGFloat) -> Font {
        Font(.custom(name: name, size: fixedSize, relativeTo: nil, fixed: true))
    }

    private func adding(_ adjustment: Adjustment) -> Font {
        var copy = self
        copy._adjustments.append(adjustment)
        return copy
    }

    public func italic() -> Font { adding(.italic) }
    public func smallCaps() -> Font { adding(.smallCaps) }
    public func lowercaseSmallCaps() -> Font { adding(.lowercaseSmallCaps) }
    public func uppercaseSmallCaps() -> Font { adding(.uppercaseSmallCaps) }

    /// Returns the font with digits of equal width.
    public func monospacedDigit() -> Font { adding(.monospacedDigit) }

    /// Returns the fixed-width version of the font.
    public func monospaced() -> Font { adding(.monospaced) }

    public func weight(_ weight: Weight) -> Font { adding(.weight(weight)) }
    public func width(_ width: Width) -> Font { adding(.width(width)) }
    public func bold() -> Font { adding(.bold) }
    public func leading(_ leading: Leading) -> Font { adding(.leading(leading)) }
}
