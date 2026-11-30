import Foundation

// MARK: - Environment values behind modifiers

extension EnvironmentValues {
    private enum ForegroundStylesKey: EnvironmentKey { static var defaultValue: [AnyShapeStyle] { [] } }
    private enum TintKey: EnvironmentKey { static var defaultValue: AnyShapeStyle? { nil } }
    private enum LabelsHiddenKey: EnvironmentKey { static var defaultValue: Bool { false } }
    private enum TextSelectionKey: EnvironmentKey { static var defaultValue: Bool { false } }
    private enum FontWeightKey: EnvironmentKey { static var defaultValue: Font.Weight? { nil } }
    private enum FontDesignKey: EnvironmentKey { static var defaultValue: Font.Design? { nil } }
    private enum FontWidthKey: EnvironmentKey { static var defaultValue: Font.Width? { nil } }
    private enum BoldKey: EnvironmentKey { static var defaultValue: Bool { false } }
    private enum ItalicKey: EnvironmentKey { static var defaultValue: Bool { false } }
    private enum MonospacedKey: EnvironmentKey { static var defaultValue: Bool { false } }
    private enum MonospacedDigitKey: EnvironmentKey { static var defaultValue: Bool { false } }
    private enum UnderlineKey: EnvironmentKey { static var defaultValue: Text.LineStyle? { nil } }
    private enum StrikethroughKey: EnvironmentKey { static var defaultValue: Text.LineStyle? { nil } }
    private enum KerningKey: EnvironmentKey { static var defaultValue: CGFloat { 0 } }
    private enum TrackingKey: EnvironmentKey { static var defaultValue: CGFloat { 0 } }
    private enum BaselineOffsetKey: EnvironmentKey { static var defaultValue: CGFloat { 0 } }
    private enum TextCaseKey: EnvironmentKey { static var defaultValue: Text.Case? { nil } }
    private enum ImageScaleKey: EnvironmentKey { static var defaultValue: Image.Scale { .medium } }
    private enum LineLimitRangeKey: EnvironmentKey { static var defaultValue: _LineLimit? { nil } }

    /// The styles set with `foregroundStyle`: primary first, then the levels below it.
    internal var _foregroundStyles: [AnyShapeStyle] {
        get { self[ForegroundStylesKey.self] }
        set { self[ForegroundStylesKey.self] = newValue }
    }

    internal var _tint: AnyShapeStyle? {
        get { self[TintKey.self] }
        set { self[TintKey.self] = newValue }
    }

    internal var _labelsHidden: Bool {
        get { self[LabelsHiddenKey.self] }
        set { self[LabelsHiddenKey.self] = newValue }
    }

    internal var _textSelectionEnabled: Bool {
        get { self[TextSelectionKey.self] }
        set { self[TextSelectionKey.self] = newValue }
    }

    internal var _fontWeight: Font.Weight? {
        get { self[FontWeightKey.self] }
        set { self[FontWeightKey.self] = newValue }
    }

    internal var _fontDesign: Font.Design? {
        get { self[FontDesignKey.self] }
        set { self[FontDesignKey.self] = newValue }
    }

    internal var _fontWidth: Font.Width? {
        get { self[FontWidthKey.self] }
        set { self[FontWidthKey.self] = newValue }
    }

    internal var _bold: Bool {
        get { self[BoldKey.self] }
        set { self[BoldKey.self] = newValue }
    }

    internal var _italic: Bool {
        get { self[ItalicKey.self] }
        set { self[ItalicKey.self] = newValue }
    }

    internal var _monospaced: Bool {
        get { self[MonospacedKey.self] }
        set { self[MonospacedKey.self] = newValue }
    }

    internal var _monospacedDigit: Bool {
        get { self[MonospacedDigitKey.self] }
        set { self[MonospacedDigitKey.self] = newValue }
    }

    internal var _underline: Text.LineStyle? {
        get { self[UnderlineKey.self] }
        set { self[UnderlineKey.self] = newValue }
    }

    internal var _strikethrough: Text.LineStyle? {
        get { self[StrikethroughKey.self] }
        set { self[StrikethroughKey.self] = newValue }
    }

    internal var _kerning: CGFloat {
        get { self[KerningKey.self] }
        set { self[KerningKey.self] = newValue }
    }

    internal var _tracking: CGFloat {
        get { self[TrackingKey.self] }
        set { self[TrackingKey.self] = newValue }
    }

    internal var _baselineOffset: CGFloat {
        get { self[BaselineOffsetKey.self] }
        set { self[BaselineOffsetKey.self] = newValue }
    }

    /// The limits set with the range and reserving forms of `lineLimit`.
    internal var _lineLimitRange: _LineLimit? {
        get { self[LineLimitRangeKey.self] }
        set { self[LineLimitRangeKey.self] = newValue }
    }

    /// A change of letter case applied to text when it is shown.
    public var textCase: Text.Case? {
        get { self[TextCaseKey.self] }
        set { self[TextCaseKey.self] = newValue }
    }

    /// The size of symbol images relative to the text around them.
    public var imageScale: Image.Scale {
        get { self[ImageScaleKey.self] }
        set { self[ImageScaleKey.self] = newValue }
    }
}

/// The least and greatest number of lines text may take, and whether it
/// reserves space for the greatest.
internal struct _LineLimit: Equatable, Sendable {
    var minimum: Int?
    var maximum: Int?
    var reservesSpace: Bool
}

// MARK: - Foreground, tint and colour scheme

internal struct _PreferredColorSchemeModifier: _PrimitiveModifier {
    var colorScheme: ColorScheme?
}

/// A level of the foreground style that was in force where this style was
/// set. `foregroundStyle(.secondary)` means the secondary level of the
/// foreground style around the view, so inside a blue foreground it is a
/// fainter blue; the environment holds only the innermost foreground style,
/// so the outer one is kept here.
internal struct _ForegroundLevelStyle: ShapeStyle {
    var outer: [AnyShapeStyle]
    var level: Int
}

/// The styles to store as an environment's foreground style: each one that
/// names a level of the foreground style is tied to the one in `environment`.
internal func _boundForeground(_ styles: [AnyShapeStyle], to environment: EnvironmentValues) -> [AnyShapeStyle] {
    let outer = environment._foregroundStyles
    return styles.map { style in
        if let hierarchical = style._base as? HierarchicalShapeStyle {
            return AnyShapeStyle(_ForegroundLevelStyle(outer: outer, level: hierarchical._level))
        }
        if style._base is ForegroundStyle {
            return AnyShapeStyle(_ForegroundLevelStyle(outer: outer, level: 0))
        }
        return style
    }
}

nonisolated extension View {
    /// Sets the style of foreground elements, such as text and symbols.
    public func foregroundStyle<S: ShapeStyle>(_ style: S) -> some View {
        modifier(_EnvironmentTransformModifier { $0._foregroundStyles = _boundForeground([AnyShapeStyle(style)], to: $0) })
    }

    /// Sets the primary and secondary levels of the foreground style.
    public func foregroundStyle<S1: ShapeStyle, S2: ShapeStyle>(_ primary: S1, _ secondary: S2) -> some View {
        let styles = [AnyShapeStyle(primary), AnyShapeStyle(secondary)]
        return modifier(_EnvironmentTransformModifier { $0._foregroundStyles = _boundForeground(styles, to: $0) })
    }

    /// Sets the primary, secondary and tertiary levels of the foreground style.
    public func foregroundStyle<S1: ShapeStyle, S2: ShapeStyle, S3: ShapeStyle>(
        _ primary: S1, _ secondary: S2, _ tertiary: S3
    ) -> some View {
        let styles = [AnyShapeStyle(primary), AnyShapeStyle(secondary), AnyShapeStyle(tertiary)]
        return modifier(_EnvironmentTransformModifier { $0._foregroundStyles = _boundForeground(styles, to: $0) })
    }

    /// Sets the colour of foreground elements; nil restores the default.
    public func foregroundColor(_ color: Color?) -> some View {
        environment(\._foregroundStyles, color.map { [AnyShapeStyle($0)] } ?? [])
    }

    /// Sets the tint colour of controls in the view; nil restores the default.
    public func tint(_ tint: Color?) -> some View {
        environment(\._tint, tint.map { AnyShapeStyle($0) })
    }

    /// Sets the tint style of controls in the view; nil restores the default.
    public func tint<S: ShapeStyle>(_ tint: S?) -> some View {
        environment(\._tint, tint.map { AnyShapeStyle($0) })
    }

    /// Asks that the enclosing window or presentation use a colour scheme.
    public func preferredColorScheme(_ colorScheme: ColorScheme?) -> some View {
        modifier(_PreferredColorSchemeModifier(colorScheme: colorScheme))
    }

    /// Sets how symbol images in the view are coloured.
    public func symbolRenderingMode(_ mode: SymbolRenderingMode?) -> some View {
        environment(\.symbolRenderingMode, mode)
    }

    /// Sets the size of symbol images in the view relative to their font.
    public func imageScale(_ scale: Image.Scale) -> some View {
        environment(\.imageScale, scale)
    }
}

// MARK: - Text

nonisolated extension View {
    /// Sets the default font of text in the view.
    public func font(_ font: Font?) -> some View {
        environment(\.font, font)
    }

    /// Sets the weight of text in the view.
    public func fontWeight(_ weight: Font.Weight?) -> some View {
        environment(\._fontWeight, weight)
    }

    /// Sets the design of the font of text in the view.
    public func fontDesign(_ design: Font.Design?) -> some View {
        environment(\._fontDesign, design)
    }

    /// Sets the width of the font of text in the view.
    public func fontWidth(_ width: Font.Width?) -> some View {
        environment(\._fontWidth, width)
    }

    /// Makes text in the view bold.
    public func bold(_ isActive: Bool = true) -> some View {
        environment(\._bold, isActive)
    }

    /// Makes text in the view italic.
    public func italic(_ isActive: Bool = true) -> some View {
        environment(\._italic, isActive)
    }

    /// Gives text in the view a fixed-width font.
    public func monospaced(_ isActive: Bool = true) -> some View {
        environment(\._monospaced, isActive)
    }

    /// Gives digits in the view's text equal widths.
    public func monospacedDigit() -> some View {
        environment(\._monospacedDigit, true)
    }

    /// Underlines text in the view.
    public func underline(
        _ isActive: Bool = true, pattern: Text.LineStyle.Pattern = .solid, color: Color? = nil
    ) -> some View {
        environment(\._underline, isActive ? Text.LineStyle(pattern: pattern, color: color) : nil)
    }

    /// Strikes through text in the view.
    public func strikethrough(
        _ isActive: Bool = true, pattern: Text.LineStyle.Pattern = .solid, color: Color? = nil
    ) -> some View {
        environment(\._strikethrough, isActive ? Text.LineStyle(pattern: pattern, color: color) : nil)
    }

    /// Sets the spacing between the characters of text in the view.
    public func kerning(_ kerning: CGFloat) -> some View {
        environment(\._kerning, kerning)
    }

    /// Sets the tracking of text in the view.
    public func tracking(_ tracking: CGFloat) -> some View {
        environment(\._tracking, tracking)
    }

    /// Moves text in the view up, or down if negative, from its baseline.
    public func baselineOffset(_ baselineOffset: CGFloat) -> some View {
        environment(\._baselineOffset, baselineOffset)
    }

    /// Changes the letter case of text in the view; nil shows it as written.
    public func textCase(_ textCase: Text.Case?) -> some View {
        environment(\.textCase, textCase)
    }

    /// Limits text in the view to a number of lines; nil removes the limit.
    public func lineLimit(_ number: Int?) -> some View {
        environment(\.lineLimit, number)
    }

    /// Lets text in the view take at least a number of lines.
    public func lineLimit(_ limit: PartialRangeFrom<Int>) -> some View {
        environment(\._lineLimitRange, _LineLimit(minimum: limit.lowerBound, maximum: nil, reservesSpace: false))
    }

    /// Limits text in the view to a number of lines.
    public func lineLimit(_ limit: PartialRangeThrough<Int>) -> some View {
        environment(\._lineLimitRange, _LineLimit(minimum: nil, maximum: limit.upperBound, reservesSpace: false))
    }

    /// Keeps the number of lines of text in the view within a range.
    public func lineLimit(_ limit: ClosedRange<Int>) -> some View {
        environment(\._lineLimitRange,
                    _LineLimit(minimum: limit.lowerBound, maximum: limit.upperBound, reservesSpace: false))
    }

    /// Limits text to a number of lines, optionally always taking the space for them.
    public func lineLimit(_ limit: Int, reservesSpace: Bool) -> some View {
        environment(\._lineLimitRange, _LineLimit(minimum: nil, maximum: limit, reservesSpace: reservesSpace))
    }

    /// Sets where text that does not fit is cut.
    public func truncationMode(_ mode: Text.TruncationMode) -> some View {
        environment(\.truncationMode, mode)
    }

    /// Sets how the lines of multi-line text are aligned.
    public func multilineTextAlignment(_ alignment: TextAlignment) -> some View {
        environment(\.multilineTextAlignment, alignment)
    }

    /// Sets the distance between lines of text.
    public func lineSpacing(_ lineSpacing: CGFloat) -> some View {
        environment(\.lineSpacing, lineSpacing)
    }

    /// Sets the smallest fraction of its size that text may shrink to in order to fit.
    public func minimumScaleFactor(_ factor: CGFloat) -> some View {
        environment(\.minimumScaleFactor, factor)
    }

    /// Lets the space between characters shrink to fit text in a line.
    public func allowsTightening(_ flag: Bool) -> some View {
        environment(\.allowsTightening, flag)
    }

    /// Sets whether the user can select text in the view.
    public func textSelection<S: TextSelectability>(_ selectability: S) -> some View {
        environment(\._textSelectionEnabled, S.allowsSelection)
    }
}

// MARK: - Controls

internal struct _HelpModifier: _PrimitiveModifier {
    var text: Text
}

internal struct _NavigationTitleModifier: _PrimitiveModifier {
    var title: Text
}

nonisolated extension View {
    /// Sets whether controls in the view accept interaction. A disabled
    /// ancestor keeps its descendants disabled.
    public func disabled(_ disabled: Bool) -> some View {
        modifier(_EnvironmentTransformModifier { $0.isEnabled = $0.isEnabled && !disabled })
    }

    /// Sets the size of controls in the view.
    public func controlSize(_ controlSize: ControlSize) -> some View {
        environment(\.controlSize, controlSize)
    }

    /// Hides the labels of controls in the view, keeping them for accessibility.
    public func labelsHidden() -> some View {
        environment(\._labelsHidden, true)
    }

    /// Adds help text, shown as a tooltip.
    public func help(_ textKey: LocalizedStringKey) -> some View {
        modifier(_HelpModifier(text: Text(textKey)))
    }

    /// Adds help text, shown as a tooltip.
    public func help(_ text: Text) -> some View {
        modifier(_HelpModifier(text: text))
    }

    /// Adds help text, shown as a tooltip.
    @_disfavoredOverload
    public func help<S: StringProtocol>(_ text: S) -> some View {
        modifier(_HelpModifier(text: Text(text)))
    }

    /// Sets the title of the window or navigation container the view is in.
    public func navigationTitle(_ title: Text) -> some View {
        modifier(_NavigationTitleModifier(title: title))
    }

    /// Sets the title of the window or navigation container the view is in.
    public func navigationTitle(_ titleKey: LocalizedStringKey) -> some View {
        modifier(_NavigationTitleModifier(title: Text(titleKey)))
    }

    /// Sets the title of the window or navigation container the view is in.
    @_disfavoredOverload
    public func navigationTitle<S: StringProtocol>(_ title: S) -> some View {
        modifier(_NavigationTitleModifier(title: Text(title)))
    }
}
