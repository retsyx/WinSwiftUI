import Foundation

/// A view that shows one or more lines of read-only text.
public struct Text: Equatable, Sendable {
    public typealias Body = Never

    /// How a date is shown.
    public struct DateStyle: Hashable, Sendable {
        internal let _raw: Int

        /// The time of day, such as 11:23 PM.
        public static let time = DateStyle(_raw: 0)
        /// The date, such as June 3, 2019.
        public static let date = DateStyle(_raw: 1)
        /// The time from now, such as 2 hours, 23 minutes.
        public static let relative = DateStyle(_raw: 2)
        /// The signed time from now, such as +3 hours.
        public static let offset = DateStyle(_raw: 3)
        /// A running timer counting from the date.
        public static let timer = DateStyle(_raw: 4)
    }

    /// Where text that does not fit is cut.
    public enum TruncationMode: Hashable, Sendable {
        case head, tail, middle
    }

    /// A change of letter case applied when text is shown.
    public enum Case: Hashable, Sendable {
        case uppercase, lowercase
    }

    /// The pattern and colour of an underline or strikethrough.
    public struct LineStyle: Hashable, Sendable {
        /// The pattern of a line.
        public struct Pattern: Hashable, Sendable {
            internal let _raw: Int
            public static let solid = Pattern(_raw: 0)
            public static let dot = Pattern(_raw: 1)
            public static let dash = Pattern(_raw: 2)
            public static let dashDot = Pattern(_raw: 3)
            public static let dashDotDot = Pattern(_raw: 4)
        }

        internal var _pattern: Pattern
        internal var _color: Color?

        public init(pattern: Pattern = .solid, color: Color? = nil) {
            _pattern = pattern
            _color = color
        }

        /// A single solid line in the text's colour.
        public static let single = LineStyle()
    }

    internal indirect enum Storage: Equatable, Sendable {
        case verbatim(String)
        case localized(LocalizedStringKey, tableName: String?, bundle: _IdentityBox<Bundle>?)
        case attributed(AttributedString)
        case date(Date, DateStyle)
        case image(Image)
        case concatenated(Text, Text)
    }

    internal enum Modifier: Equatable, Sendable {
        case font(Font?)
        case fontWeight(Font.Weight?)
        case fontDesign(Font.Design?)
        case fontWidth(Font.Width?)
        case foregroundColor(Color?)
        case foregroundStyle(_TextStyleBox)
        case bold(Bool)
        case italic(Bool)
        case monospaced(Bool)
        case monospacedDigit
        case underline(LineStyle?)
        case strikethrough(LineStyle?)
        case kerning(CGFloat)
        case tracking(CGFloat)
        case baselineOffset(CGFloat)
    }

    internal var _storage: Storage
    internal var _modifiers: [Modifier] = []

    internal init(_storage: Storage) { self._storage = _storage }

    /// Text looked up by a localization key. A string literal makes this kind of text.
    public init(_ key: LocalizedStringKey, tableName: String? = nil, bundle: Bundle? = nil, comment: StaticString? = nil) {
        _storage = .localized(key, tableName: tableName, bundle: bundle.map(_IdentityBox.init))
    }

    /// Text shown as given, without localization. A string variable makes this kind of text.
    @_disfavoredOverload
    public init<S: StringProtocol>(_ content: S) {
        _storage = .verbatim(String(content))
    }

    /// Text shown as given, without localization.
    public init(verbatim content: String) {
        _storage = .verbatim(content)
    }

    /// Text with the attributes of an attributed string. Disfavoured so that
    /// a string literal, which an attributed string can also be written as,
    /// makes a localization key.
    @_disfavoredOverload
    public init(_ attributedContent: AttributedString) {
        _storage = .attributed(attributedContent)
    }

    /// A date, shown in a style and kept up to date.
    public init(_ date: Date, style: DateStyle) {
        _storage = .date(date, style)
    }

    /// A value formatted by a format style.
    public init<F: FormatStyle>(_ input: F.FormatInput, format: F) where F.FormatInput: Equatable, F.FormatOutput == String {
        _storage = .verbatim(format.format(input))
    }

    /// An image placed in line with text.
    public init(_ image: Image) {
        _storage = .image(image)
    }

    /// Joins two pieces of text, each keeping its own modifiers.
    public static func + (lhs: Text, rhs: Text) -> Text {
        Text(_storage: .concatenated(lhs, rhs))
    }

    /// The text's characters without styling or localization lookup.
    internal var _plainString: String {
        switch _storage {
        case .verbatim(let string):
            return string
        case .localized(let key, _, _):
            return key._unlocalizedString
        case .attributed(let attributed):
            return String(attributed.characters)
        case .date(let date, let style):
            switch style {
            case .time: return date.formatted(date: .omitted, time: .shortened)
            case .date: return date.formatted(date: .long, time: .omitted)
            default: return date.formatted()
            }
        case .image:
            return ""
        case .concatenated(let first, let second):
            return first._plainString + second._plainString
        }
    }

    private func adding(_ modifier: Modifier) -> Text {
        var copy = self
        copy._modifiers.append(modifier)
        return copy
    }

    // MARK: Styling that keeps the result a Text

    public func font(_ font: Font?) -> Text { adding(.font(font)) }
    public func fontWeight(_ weight: Font.Weight?) -> Text { adding(.fontWeight(weight)) }
    public func fontDesign(_ design: Font.Design?) -> Text { adding(.fontDesign(design)) }
    public func fontWidth(_ width: Font.Width?) -> Text { adding(.fontWidth(width)) }
    public func foregroundColor(_ color: Color?) -> Text { adding(.foregroundColor(color)) }

    public func foregroundStyle<S: ShapeStyle>(_ style: S) -> Text {
        adding(.foregroundStyle(_TextStyleBox(style)))
    }

    public func bold() -> Text { adding(.bold(true)) }
    public func bold(_ isActive: Bool) -> Text { adding(.bold(isActive)) }
    public func italic() -> Text { adding(.italic(true)) }
    public func italic(_ isActive: Bool) -> Text { adding(.italic(isActive)) }
    public func monospaced(_ isActive: Bool = true) -> Text { adding(.monospaced(isActive)) }
    public func monospacedDigit() -> Text { adding(.monospacedDigit) }

    public func underline(_ isActive: Bool = true, color: Color? = nil) -> Text {
        adding(.underline(isActive ? LineStyle(color: color) : nil))
    }

    public func underline(_ isActive: Bool = true, pattern: LineStyle.Pattern, color: Color? = nil) -> Text {
        adding(.underline(isActive ? LineStyle(pattern: pattern, color: color) : nil))
    }

    public func strikethrough(_ isActive: Bool = true, color: Color? = nil) -> Text {
        adding(.strikethrough(isActive ? LineStyle(color: color) : nil))
    }

    public func strikethrough(_ isActive: Bool = true, pattern: LineStyle.Pattern, color: Color? = nil) -> Text {
        adding(.strikethrough(isActive ? LineStyle(pattern: pattern, color: color) : nil))
    }

    /// Sets the spacing between characters.
    public func kerning(_ kerning: CGFloat) -> Text { adding(.kerning(kerning)) }

    /// Sets the tracking: spacing added after each character.
    public func tracking(_ tracking: CGFloat) -> Text { adding(.tracking(tracking)) }

    /// Moves the text up, or down if negative, from its baseline.
    public func baselineOffset(_ baselineOffset: CGFloat) -> Text { adding(.baselineOffset(baselineOffset)) }
}

extension Text: View, _PrimitiveView {}

/// A shape style kept by a `Text`. Two are equal when both are the same colour.
internal struct _TextStyleBox: Equatable, Sendable {
    let style: AnyShapeStyle

    init<S: ShapeStyle>(_ style: S) { self.style = AnyShapeStyle(style) }

    static func == (lhs: _TextStyleBox, rhs: _TextStyleBox) -> Bool {
        guard let left = lhs.style._base as? Color, let right = rhs.style._base as? Color else { return false }
        return left == right
    }
}

// MARK: - Selection

/// Whether the user can select the text of a view.
public protocol TextSelectability {
    static var allowsSelection: Bool { get }
}

/// Text that the user can select.
public struct EnabledTextSelectability: TextSelectability {
    public static let allowsSelection = true
}

/// Text that the user cannot select.
public struct DisabledTextSelectability: TextSelectability {
    public static let allowsSelection = false
}

extension TextSelectability where Self == EnabledTextSelectability {
    public static var enabled: EnabledTextSelectability { EnabledTextSelectability() }
}

extension TextSelectability where Self == DisabledTextSelectability {
    public static var disabled: DisabledTextSelectability { DisabledTextSelectability() }
}

// MARK: - Attributed string attributes

extension AttributeScopes {
    /// The attributes SwiftUI defines for attributed strings shown by `Text`.
    public struct SwiftUIAttributes: AttributeScope {
        public let font: FontAttribute
        public let foregroundColor: ForegroundColorAttribute
        public let backgroundColor: BackgroundColorAttribute
        public let strikethroughStyle: StrikethroughStyleAttribute
        public let underlineStyle: UnderlineStyleAttribute
        public let kern: KerningAttribute
        public let tracking: TrackingAttribute
        public let baselineOffset: BaselineOffsetAttribute
        public let foundation: AttributeScopes.FoundationAttributes

        public enum FontAttribute: AttributedStringKey {
            public typealias Value = Font
            public static let name = "SwiftUI.Font"
        }

        public enum ForegroundColorAttribute: AttributedStringKey {
            public typealias Value = Color
            public static let name = "SwiftUI.ForegroundColor"
        }

        public enum BackgroundColorAttribute: AttributedStringKey {
            public typealias Value = Color
            public static let name = "SwiftUI.BackgroundColor"
        }

        public enum StrikethroughStyleAttribute: AttributedStringKey {
            public typealias Value = Text.LineStyle
            public static let name = "SwiftUI.StrikethroughStyle"
        }

        public enum UnderlineStyleAttribute: AttributedStringKey {
            public typealias Value = Text.LineStyle
            public static let name = "SwiftUI.UnderlineStyle"
        }

        public enum KerningAttribute: AttributedStringKey {
            public typealias Value = CGFloat
            public static let name = "SwiftUI.Kern"
        }

        public enum TrackingAttribute: AttributedStringKey {
            public typealias Value = CGFloat
            public static let name = "SwiftUI.Tracking"
        }

        public enum BaselineOffsetAttribute: AttributedStringKey {
            public typealias Value = CGFloat
            public static let name = "SwiftUI.BaselineOffset"
        }
    }

    public var swiftUI: SwiftUIAttributes.Type { SwiftUIAttributes.self }
}

extension AttributeDynamicLookup {
    public subscript<T: AttributedStringKey>(
        dynamicMember keyPath: KeyPath<AttributeScopes.SwiftUIAttributes, T>
    ) -> T {
        self[T.self]
    }
}
