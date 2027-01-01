import Foundation
import FoundationCompat
import ShimSupport
import WSUAppKit
import WSUCoreGraphics
import WSUPlatform

// Turning SwiftUI's values into the platform's: colours, styles, fonts,
// paths and text. A node resolves what it shows when it is updated, because
// the answers depend on its environment (the colour scheme, the foreground
// style, the font), and hands the platform plain values.

// MARK: - Colours

extension Color.System {
    /// macOS's system colours in sRGB, for the light and the dark appearance.
    fileprivate var components: (light: (Int, Int, Int), dark: (Int, Int, Int)) {
        switch self {
        case .red: return ((255, 59, 48), (255, 69, 58))
        case .orange: return ((255, 149, 0), (255, 159, 10))
        case .yellow: return ((255, 204, 0), (255, 214, 10))
        case .green: return ((40, 205, 65), (50, 215, 75))
        case .mint: return ((0, 199, 190), (102, 212, 207))
        case .teal: return ((89, 173, 196), (106, 196, 220))
        case .cyan: return ((85, 190, 240), (90, 200, 245))
        case .blue: return ((0, 122, 255), (10, 132, 255))
        case .indigo: return ((88, 86, 214), (94, 92, 230))
        case .purple: return ((175, 82, 222), (191, 90, 242))
        case .pink: return ((255, 45, 85), (255, 55, 95))
        case .brown: return ((162, 132, 94), (172, 142, 104))
        case .gray: return ((142, 142, 147), (152, 152, 157))
        // Resolved separately: they are not fixed colours.
        case .primary, .secondary, .accentColor: return ((0, 0, 0), (255, 255, 255))
        }
    }
}

/// The opacity of each level of the foreground style on macOS: the label
/// colour and its secondary to quinary forms.
private func _labelOpacity(level: Int, scheme: ColorScheme) -> Float {
    let light: [Float] = [0.85, 0.5, 0.26, 0.1, 0.05]
    let dark: [Float] = [0.85, 0.55, 0.25, 0.1, 0.05]
    let table = scheme == .dark ? dark : light
    return table[min(max(level, 0), table.count - 1)]
}

/// The colour of content at a level of the default foreground style: black
/// in the light appearance and white in the dark, fainter at each level.
internal func _labelColor(level: Int, scheme: ColorScheme) -> PlatformColor {
    let white: Float = scheme == .dark ? 1 : 0
    return PlatformColor(red: white, green: white, blue: white, alpha: _labelOpacity(level: level, scheme: scheme))
}

/// Converts a component from linear light to sRGB's encoding.
private func _encodeSRGB(_ linear: Double) -> Double {
    linear <= 0.0031308 ? linear * 12.92 : 1.055 * Foundation.pow(linear, 1 / 2.4) - 0.055
}

/// Converts a component from sRGB's encoding to linear light.
private func _decodeSRGB(_ encoded: Double) -> Double {
    encoded <= 0.04045 ? encoded / 12.92 : Foundation.pow((encoded + 0.055) / 1.055, 2.4)
}

extension Color {
    /// The colour as the platform draws it, in an environment.
    @MainActor
    internal func _resolve(in environment: EnvironmentValues) -> PlatformColor {
        Color._resolve(_storage, in: environment)
    }

    @MainActor
    private static func _resolve(_ storage: Storage, in environment: EnvironmentValues) -> PlatformColor {
        switch storage {
        case .rgba(let space, let red, let green, let blue, let opacity):
            switch space {
            case .sRGB:
                return PlatformColor(red: Float(red), green: Float(green), blue: Float(blue), alpha: Float(opacity))
            case .sRGBLinear:
                return PlatformColor(red: Float(_encodeSRGB(red)), green: Float(_encodeSRGB(green)),
                                     blue: Float(_encodeSRGB(blue)), alpha: Float(opacity))
            case .displayP3:
                // Display P3 to sRGB, through linear light. Colours outside
                // sRGB's gamut are clipped to it.
                let r = _decodeSRGB(red), g = _decodeSRGB(green), b = _decodeSRGB(blue)
                let sr = 1.2249401 * r - 0.2249404 * g
                let sg = -0.0420569 * r + 1.0420571 * g
                let sb = -0.0196376 * r - 0.0786361 * g + 1.0982735 * b
                func encode(_ value: Double) -> Float { Float(_encodeSRGB(min(max(value, 0), 1))) }
                return PlatformColor(red: encode(sr), green: encode(sg), blue: encode(sb), alpha: Float(opacity))
            }
        case .hsba(let hue, let saturation, let brightness, let opacity):
            let rgb = Color._rgb(hue: hue, saturation: saturation, brightness: brightness)
            return PlatformColor(red: Float(rgb.red), green: Float(rgb.green), blue: Float(rgb.blue), alpha: Float(opacity))
        case .system(let system):
            switch system {
            case .primary: return _labelColor(level: 0, scheme: environment.colorScheme)
            case .secondary: return _labelColor(level: 1, scheme: environment.colorScheme)
            case .accentColor:
                if let tint = environment._tint { return _resolveColor(of: tint, in: environment, level: 0) }
                return Platform.current.appearance.accent
            default:
                let pair = system.components
                let (red, green, blue) = environment.colorScheme == .dark ? pair.dark : pair.light
                return PlatformColor(red: Float(red) / 255, green: Float(green) / 255, blue: Float(blue) / 255)
            }
        case .named(let name, _):
            // A colour from an asset catalogue. The shim has no catalogues yet.
            fatalError("WinSwiftUI: Color(\"\(name)\") is not implemented yet: colours from asset catalogues")
        case .platform(let box):
            // A colour of AppKit's that follows the appearance follows the
            // environment's here, as every colour of a view does.
            var color = PlatformColor.black
            NSAppearance(named: environment.colorScheme == .dark ? .darkAqua : .aqua)?
                .performAsCurrentDrawingAppearance { color = _platformColor(box.object) }
            return color
        case .cgColor(let box):
            return _platformColor(box.object)
        case .opacity(let base, let factor):
            var color = _resolve(base, in: environment)
            color.alpha *= Float(factor)
            return color
        }
    }
}

extension Color {
    /// The colour as an AppKit colour, for `NSColor(_:)`.
    ///
    /// A colour with fixed components becomes that component colour. One
    /// that follows the appearance stays dynamic, resolved by AppKit each
    /// time it is used: a system colour is AppKit's system colour of the
    /// same name (the two tables hold the same numbers), `primary` and
    /// `secondary` are the label colours, the accent is the control accent
    /// colour, and any of them made fainter is a dynamic colour that fades
    /// whatever the base resolves to. There is no environment here, so a
    /// tint set on a view is not seen: the accent is the app's.
    internal var _nsColor: NSColor { Color._nsColor(_storage) }

    private static func _nsColor(_ storage: Storage) -> NSColor {
        switch storage {
        case .rgba(let space, let red, let green, let blue, let opacity):
            switch space {
            case .sRGB:
                return NSColor(srgbRed: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(opacity))
            case .sRGBLinear:
                // AppKit's extended sRGB carries the encoded components.
                return NSColor(red: CGFloat(_encodeSRGBExtended(red)), green: CGFloat(_encodeSRGBExtended(green)),
                               blue: CGFloat(_encodeSRGBExtended(blue)), alpha: CGFloat(opacity))
            case .displayP3:
                return NSColor(displayP3Red: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue),
                               alpha: CGFloat(opacity))
            }
        case .hsba(let hue, let saturation, let brightness, let opacity):
            let rgb = Color._rgb(hue: hue, saturation: saturation, brightness: brightness)
            return NSColor(srgbRed: CGFloat(rgb.red), green: CGFloat(rgb.green), blue: CGFloat(rgb.blue),
                           alpha: CGFloat(opacity))
        case .system(let system):
            switch system {
            case .red: return .systemRed
            case .orange: return .systemOrange
            case .yellow: return .systemYellow
            case .green: return .systemGreen
            case .mint: return .systemMint
            case .teal: return .systemTeal
            case .cyan: return .systemCyan
            case .blue: return .systemBlue
            case .indigo: return .systemIndigo
            case .purple: return .systemPurple
            case .pink: return .systemPink
            case .brown: return .systemBrown
            case .gray: return .systemGray
            case .primary: return .labelColor
            case .secondary: return .secondaryLabelColor
            case .accentColor: return .controlAccentColor
            }
        case .named(let name, _):
            fatalError("WinSwiftUI: Color(\"\(name)\") is not implemented yet: colours from asset catalogues")
        case .platform(let box):
            return box.object
        case .cgColor(let box):
            if let color = NSColor(cgColor: box.object) { return color }
            // A colour space AppKit has no name for: its components as sRGB.
            let color = _platformColor(box.object)
            return NSColor(srgbRed: CGFloat(color.red), green: CGFloat(color.green), blue: CGFloat(color.blue),
                           alpha: CGFloat(color.alpha))
        case .opacity(let base, let factor):
            let color = _nsColor(base)
            if color.type == .componentBased {
                return color.withAlphaComponent(color.alphaComponent * CGFloat(factor))
            }
            // The base's alpha depends on the appearance, so the product does.
            return NSColor(name: nil) { appearance in
                var faded = color
                appearance.performAsCurrentDrawingAppearance {
                    guard let resolved = color.usingColorSpace(.sRGB) else { return }
                    faded = resolved.withAlphaComponent(resolved.alphaComponent * CGFloat(factor))
                }
                return faded
            }
        }
    }
}

/// sRGB's encoding carried past 0 to 1, as extended sRGB carries it: a
/// negative value is the mirror of its positive.
private func _encodeSRGBExtended(_ linear: Double) -> Double {
    linear < 0 ? -_encodeSRGB(-linear) : _encodeSRGB(linear)
}

/// An AppKit colour as the platform draws it. A colour that cannot be
/// expressed in sRGB (a pattern, say) is drawn black.
@MainActor
internal func _platformColor(_ color: NSColor) -> PlatformColor {
    guard let converted = color.usingColorSpace(.sRGB) else { return .black }
    return PlatformColor(red: Float(converted.redComponent), green: Float(converted.greenComponent),
                         blue: Float(converted.blueComponent), alpha: Float(converted.alphaComponent))
}

/// A Core Graphics colour as the platform draws it. Its components are
/// taken to be sRGB, or a grey level when there is one colour component.
internal func _platformColor(_ color: CGColor) -> PlatformColor {
    let components = color.components ?? []
    switch components.count {
    case 4...:
        return PlatformColor(red: Float(components[0]), green: Float(components[1]), blue: Float(components[2]),
                             alpha: Float(components[3]))
    case 2:
        return PlatformColor(red: Float(components[0]), green: Float(components[0]), blue: Float(components[0]),
                             alpha: Float(components[1]))
    default:
        return .black
    }
}

// MARK: - Styles

/// The colour a style comes to in an environment. `level` is the level of
/// the foreground style asked for: 0 is primary, 1 secondary, and so on.
///
/// Every style the module declares so far is a colour once resolved. A
/// gradient or a material will need this to return a `Paint`; `_resolvePaint`
/// is where callers already ask for one.
@MainActor
internal func _resolveColor(of style: any ShapeStyle, in environment: EnvironmentValues, level: Int) -> PlatformColor {
    switch style {
    case let color as Color:
        var resolved = color._resolve(in: environment)
        // A plain colour used as the foreground style gives the lower
        // levels as fainter versions of itself, as SwiftUI does.
        if level > 0 {
            resolved.alpha *= _labelOpacity(level: level, scheme: environment.colorScheme) / _labelOpacity(level: 0, scheme: environment.colorScheme)
        }
        return resolved
    case let erased as AnyShapeStyle:
        return _resolveColor(of: erased._base, in: environment, level: level)
    case is ForegroundStyle:
        return _foregroundColor(in: environment, level: level)
    case let leveled as _ForegroundLevelStyle:
        var outer = environment
        outer._foregroundStyles = leveled.outer
        return _foregroundColor(in: outer, level: leveled.level + level)
    case let hierarchical as HierarchicalShapeStyle:
        return _foregroundColor(in: environment, level: hierarchical._level)
    case is BackgroundStyle:
        if let background = environment.backgroundStyle {
            return _resolveColor(of: background, in: environment, level: 0)
        }
        // The window background of macOS, light and dark.
        let level: Float = environment.colorScheme == .dark ? 0.118 : 0.925
        return PlatformColor(red: level, green: level, blue: level)
    case is TintShapeStyle:
        return Color.accentColor._resolve(in: environment)
    case is SeparatorShapeStyle:
        return _labelColor(level: 3, scheme: environment.colorScheme)
    case is SelectionShapeStyle:
        return Color.accentColor._resolve(in: environment)
    case let faded as any _AnyOpacityShapeStyle:
        var resolved = _resolveColor(of: faded._anyBase, in: environment, level: level)
        resolved.alpha *= Float(faded._opacity)
        return resolved
    default:
        // An app's own style resolves itself, to a style that is resolved in turn.
        return _resolveCustom(style, in: environment, level: level)
    }
}

@MainActor
private func _resolveCustom<S: ShapeStyle>(_ style: S, in environment: EnvironmentValues, level: Int) -> PlatformColor {
    if S.Resolved.self == Never.self {
        fatalError("WinSwiftUI: drawing the shape style \(S.self) is not implemented yet")
    }
    return _resolveColor(of: style.resolve(in: environment), in: environment, level: level)
}

/// The foreground style of an environment at a level: the style set with
/// `foregroundStyle` for that level, or failing that the first one made
/// fainter, or the default label colour.
@MainActor
internal func _foregroundColor(in environment: EnvironmentValues, level: Int) -> PlatformColor {
    let styles = environment._foregroundStyles
    if level < styles.count {
        return _resolveColor(of: styles[level], in: _withoutForeground(environment), level: 0)
    }
    if let first = styles.first {
        return _resolveColor(of: first, in: _withoutForeground(environment), level: level)
    }
    return _labelColor(level: level, scheme: environment.colorScheme)
}

/// The environment with no foreground style set, so that a foreground style
/// that names the foreground style (`.foregroundStyle(.secondary)`) resolves
/// against the default and not against itself.
private func _withoutForeground(_ environment: EnvironmentValues) -> EnvironmentValues {
    var copy = environment
    copy._foregroundStyles = []
    return copy
}

/// What a shape is painted with for a style in an environment.
@MainActor
internal func _resolvePaint(of style: any ShapeStyle, in environment: EnvironmentValues) -> Paint {
    .color(_resolveColor(of: style, in: environment, level: 0))
}

/// `_OpacityShapeStyle` seen without its base's type.
internal protocol _AnyOpacityShapeStyle {
    var _anyBase: any ShapeStyle { get }
    var _opacity: Double { get }
}

extension _OpacityShapeStyle: _AnyOpacityShapeStyle {
    var _anyBase: any ShapeStyle { base }
    var _opacity: Double { opacity }
}

// MARK: - Fonts

extension Font.TextStyle {
    /// The size and weight of each text style on macOS at the default size.
    fileprivate var metrics: (size: Double, weight: Int) {
        switch self {
        case .largeTitle: return (26, 400)
        case .title: return (22, 400)
        case .title2: return (17, 400)
        case .title3: return (15, 400)
        case .headline: return (13, 700)
        case .subheadline: return (11, 400)
        case .body: return (13, 400)
        case .callout: return (12, 400)
        case .footnote: return (10, 400)
        case .caption: return (10, 400)
        case .caption2: return (10, 500)
        }
    }
}

extension Font.Weight {
    /// The weight on the scale from 100 to 900 that the platform uses.
    internal var _platformWeight: Int {
        switch _value {
        case ..<(-0.7): return 100
        case ..<(-0.5): return 200
        case ..<(-0.2): return 300
        case ..<0.1: return 400
        case ..<0.27: return 500
        case ..<0.35: return 600
        case ..<0.5: return 700
        case ..<0.6: return 800
        default: return 900
        }
    }
}

extension Font.Design {
    fileprivate var platformDesign: FontDesign {
        switch self {
        case .default: return .default
        case .serif: return .serif
        case .rounded: return .rounded
        case .monospaced: return .monospaced
        }
    }
}

extension Font {
    /// The platform's description of the font.
    internal var _description: FontDescription {
        var description: FontDescription
        switch _base {
        case .textStyle(let style, let design, let weight):
            let metrics = style.metrics
            description = FontDescription(size: metrics.size, weight: weight?._platformWeight ?? metrics.weight,
                                          design: design?.platformDesign ?? .default)
        case .system(let size, let weight, let design):
            description = FontDescription(size: Double(size), weight: weight?._platformWeight ?? 400,
                                          design: design?.platformDesign ?? .default)
        case .custom(let name, let size, _, _):
            // Sizes do not scale with a text size setting: macOS has none.
            description = FontDescription(family: name, size: Double(size))
        }
        for adjustment in _adjustments {
            switch adjustment {
            case .italic: description.isItalic = true
            case .bold: description.weight = 700
            case .weight(let weight): description.weight = weight._platformWeight
            case .monospacedDigit: description.hasMonospacedDigits = true
            case .monospaced: description.design = .monospaced
            // Small capitals, widths and leading have no counterpart in the
            // platform's font description yet; the font is drawn without them.
            case .smallCaps, .lowercaseSmallCaps, .uppercaseSmallCaps, .width, .leading: break
            }
        }
        return description
    }
}

// MARK: - Paths

extension Path {
    /// The path as the platform takes it.
    internal var _platformPath: PlatformPath {
        PlatformPath(_elements.map { element in
            switch element {
            case .move(let point): return .move(to: point)
            case .line(let point): return .line(to: point)
            case .quadCurve(let point, let control): return .quadCurve(to: point, control: control)
            case .curve(let point, let control1, let control2): return .curve(to: point, control1: control1, control2: control2)
            case .closeSubpath: return .closeSubpath
            }
        })
    }
}

extension StrokeStyle {
    /// The stroke style as the platform takes it.
    internal var _platformStyle: WSUPlatform.StrokeStyle {
        let cap: LineCap
        switch lineCap {
        case .round: cap = .round
        case .square: cap = .square
        default: cap = .butt
        }
        let join: LineJoin
        switch lineJoin {
        case .round: join = .round
        case .bevel: join = .bevel
        default: join = .miter
        }
        return WSUPlatform.StrokeStyle(lineWidth: Double(lineWidth), cap: cap, join: join, miterLimit: Double(miterLimit),
                                       dashes: dash.map { Double($0) }, dashPhase: Double(dashPhase))
    }
}

// MARK: - Text

/// A `Text` as the platform draws and measures it: runs of characters with
/// their attributes, and how the lines are laid out.
internal struct _ResolvedText: Equatable {
    var runs: [TextRun]
    var options: TextLayoutOptions
    /// The font of the first run as SwiftUI names it, for platforms that
    /// measure from the font alone (the tests' arithmetic ones).
    var font: Font?

    /// All the characters, without their attributes.
    var string: String { runs.map(\.text).joined() }

    /// The text up to a number of characters.
    func prefix(_ count: Int) -> _ResolvedText {
        var result = self
        var rest = count
        result.runs = runs.compactMap { run in
            guard rest > 0 else { return nil }
            var run = run
            run.text = String(run.text.prefix(rest))
            rest -= run.text.count
            return run
        }
        return result
    }
}

/// The attributes text is drawn with, as an environment and then a `Text`'s
/// own modifiers set them.
private struct _TextAttributes {
    var font: Font
    var statedFont: Font?
    var weight: Font.Weight?
    var design: Font.Design?
    var isBold = false
    var isItalic = false
    var isMonospaced = false
    var hasMonospacedDigits = false
    var color: PlatformColor
    var isUnderlined = false
    var isStruckThrough = false
    var tracking: CGFloat = 0
    /// Only an attributed string's runs have one.
    var backgroundColor: PlatformColor?

    @MainActor
    init(_ environment: EnvironmentValues) {
        statedFont = environment.font
        font = environment.font ?? .body
        weight = environment._fontWeight
        design = environment._fontDesign
        isBold = environment._bold
        isItalic = environment._italic
        isMonospaced = environment._monospaced
        hasMonospacedDigits = environment._monospacedDigit
        color = _foregroundColor(in: environment, level: 0)
        isUnderlined = environment._underline != nil
        isStruckThrough = environment._strikethrough != nil
        tracking = environment._tracking != 0 ? environment._tracking : environment._kerning
    }

    @MainActor
    mutating func apply(_ modifier: Text.Modifier, in environment: EnvironmentValues) {
        switch modifier {
        case .font(let font):
            if let font {
                self.font = font
                statedFont = font
            }
        case .fontWeight(let weight): self.weight = weight
        case .fontDesign(let design): self.design = design
        case .fontWidth: break
        case .foregroundColor(let color):
            if let color { self.color = color._resolve(in: environment) }
        case .foregroundStyle(let box):
            color = _resolveColor(of: box.style, in: environment, level: 0)
        case .bold(let isActive): isBold = isActive
        case .italic(let isActive): isItalic = isActive
        case .monospaced(let isActive): isMonospaced = isActive
        case .monospacedDigit: hasMonospacedDigits = true
        case .underline(let style): isUnderlined = style != nil
        case .strikethrough(let style): isStruckThrough = style != nil
        case .kerning(let amount), .tracking(let amount): tracking = amount
        // The platform's runs have no baseline offset yet; the text is drawn on its line.
        case .baselineOffset: break
        }
    }

    /// The attributes of a stretch of an attributed string, which come before
    /// what the text's modifiers set. A text takes SwiftUI's attributes, a
    /// link, which shows in the tint, and Markdown's inline styles; the other
    /// frameworks' attributes are not its own. Two of SwiftUI's are not
    /// drawn, because the platform's runs have no place for them yet: the
    /// offset from the baseline (`baselineOffset`), and the pattern and colour
    /// of an underline or a strikethrough, which is one solid line in the
    /// text's colour. Nor does a click follow a link.
    @MainActor
    mutating func apply(_ run: AttributedString.Runs.Run, in environment: EnvironmentValues) {
        typealias Foundation = AttributeScopes.FoundationAttributes
        typealias SwiftUI = AttributeScopes.SwiftUIAttributes
        if let style = run[Foundation.InlinePresentationIntentAttribute.self] {
            if style.contains(.stronglyEmphasized) { isBold = true }
            if style.contains(.emphasized) { isItalic = true }
            if style.contains(.code) { isMonospaced = true }
            if style.contains(.strikethrough) { isStruckThrough = true }
        }
        if run[Foundation.LinkAttribute.self] != nil { color = Color.accentColor._resolve(in: environment) }
        if let font = run[SwiftUI.FontAttribute.self] {
            self.font = font
            statedFont = font
        }
        if let color = run[SwiftUI.ForegroundColorAttribute.self] { self.color = color._resolve(in: environment) }
        if let color = run[SwiftUI.BackgroundColorAttribute.self] { backgroundColor = color._resolve(in: environment) }
        if run[SwiftUI.UnderlineStyleAttribute.self] != nil { isUnderlined = true }
        if run[SwiftUI.StrikethroughStyleAttribute.self] != nil { isStruckThrough = true }
        if let amount = run[SwiftUI.TrackingAttribute.self] ?? run[SwiftUI.KerningAttribute.self] { tracking = amount }
    }

    var description: FontDescription {
        var description = font._description
        if let weight { description.weight = weight._platformWeight }
        if let design {
            switch design {
            case .default: description.design = .default
            case .serif: description.design = .serif
            case .rounded: description.design = .rounded
            case .monospaced: description.design = .monospaced
            }
        }
        if isBold { description.weight = max(description.weight, 700) }
        if isItalic { description.isItalic = true }
        if isMonospaced { description.design = .monospaced }
        if hasMonospacedDigits { description.hasMonospacedDigits = true }
        return description
    }

    func run(_ string: String) -> TextRun {
        TextRun(string, font: description, color: color, isUnderlined: isUnderlined, isStruckThrough: isStruckThrough,
                tracking: Double(tracking), backgroundColor: backgroundColor)
    }
}

extension Text {
    /// The text as the platform draws it in an environment.
    @MainActor
    internal func _resolve(in environment: EnvironmentValues) -> _ResolvedText {
        var runs: [TextRun] = []
        var firstFont: Font?
        appendRuns(to: &runs, firstFont: &firstFont, attributes: _TextAttributes(environment), in: environment)

        let alignment: WSUPlatform.TextAlignment
        switch environment.multilineTextAlignment {
        case .leading: alignment = .leading
        case .center: alignment = .center
        case .trailing: alignment = .trailing
        }
        let truncation: TextTruncation
        switch environment.truncationMode {
        case .head: truncation = .head
        case .middle: truncation = .middle
        case .tail: truncation = .tail
        }
        let options = TextLayoutOptions(alignment: alignment, lineLimit: environment.lineLimit, truncation: truncation,
                                        lineSpacing: Double(environment.lineSpacing),
                                        minimumScaleFactor: Double(environment.minimumScaleFactor))
        return _ResolvedText(runs: runs, options: options, font: firstFont)
    }

    /// Adds this text's runs. A concatenation, or text with text in it, keeps
    /// each part's own modifiers, applied over the whole's.
    @MainActor
    private func appendRuns(to runs: inout [TextRun], firstFont: inout Font?, attributes inherited: _TextAttributes,
                            in environment: EnvironmentValues) {
        var attributes = inherited
        for modifier in _modifiers { attributes.apply(modifier, in: environment) }

        func add(_ string: String, _ attributes: _TextAttributes) {
            // An empty run only stands for a text with no characters at all.
            if string.isEmpty, !runs.isEmpty { return }
            if runs.count == 1, runs[0].text.isEmpty { runs = [] }
            if runs.isEmpty { firstFont = attributes.statedFont }
            let run = attributes.run(string)
            // Runs with the same attributes are one run.
            if let last = runs.last, last.font == run.font, last.color == run.color, last.isUnderlined == run.isUnderlined,
               last.isStruckThrough == run.isStruckThrough, last.tracking == run.tracking,
               last.backgroundColor == run.backgroundColor {
                runs[runs.count - 1].text += run.text
            } else {
                runs.append(run)
            }
        }
        func add(_ string: AttributedString) {
            if string.characters.isEmpty { add("", attributes) }
            for run in string.runs {
                var own = attributes
                own.apply(run, in: environment)
                add(String(string.characters[run.range]), own)
            }
        }

        switch _storage {
        case .concatenated(let first, let second):
            first.appendRuns(to: &runs, firstFont: &firstFont, attributes: attributes, in: environment)
            second.appendRuns(to: &runs, firstFont: &firstFont, attributes: attributes, in: environment)
        case .attributed(let string):
            add(string)
        case .localized(let key, _, _):
            for piece in key._pieces {
                switch piece {
                case .string(let string): add(string, attributes)
                case .text(let text): text.appendRuns(to: &runs, firstFont: &firstFont, attributes: attributes, in: environment)
                case .attributed(let string): add(string)
                }
            }
        default:
            add(_plainString, attributes)
        }
    }
}
