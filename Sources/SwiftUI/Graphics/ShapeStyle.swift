import Foundation

/// A colour or pattern used to fill or stroke a shape or to draw text.
public protocol ShapeStyle: Sendable {
    /// The concrete style this one resolves to in an environment.
    associatedtype Resolved: ShapeStyle = Never

    /// Evaluates the style in an environment.
    func resolve(in environment: EnvironmentValues) -> Resolved
}

extension Never: ShapeStyle {
    public typealias Resolved = Never
    public func resolve(in environment: EnvironmentValues) -> Never { switch self {} }
}

extension ShapeStyle where Resolved == Never {
    /// Built-in styles are resolved by the renderer, not through this method.
    public func resolve(in environment: EnvironmentValues) -> Never {
        fatalError("WinSwiftUI: \(Self.self) is a built-in style and resolves in the renderer")
    }
}

/// The foreground style of the environment the style is used in.
public struct ForegroundStyle: ShapeStyle {
    public init() {}
}

/// The background style of the environment the style is used in.
public struct BackgroundStyle: ShapeStyle {
    public init() {}
}

/// The tint colour of the environment the style is used in.
public struct TintShapeStyle: ShapeStyle {
    public init() {}
}

/// The style of separators between content.
public struct SeparatorShapeStyle: ShapeStyle {
    public init() {}
}

/// The style of selected content.
public struct SelectionShapeStyle: ShapeStyle {
    public init() {}
}

/// A level of the foreground style: primary, or one of the dimmer levels.
public struct HierarchicalShapeStyle: ShapeStyle, Hashable {
    internal let _level: Int

    public static let primary = HierarchicalShapeStyle(_level: 0)
    public static let secondary = HierarchicalShapeStyle(_level: 1)
    public static let tertiary = HierarchicalShapeStyle(_level: 2)
    public static let quaternary = HierarchicalShapeStyle(_level: 3)
    public static let quinary = HierarchicalShapeStyle(_level: 4)
}

/// A style whose concrete type has been erased.
public struct AnyShapeStyle: ShapeStyle {
    internal let _base: any ShapeStyle

    public init<S: ShapeStyle>(_ style: S) {
        if let erased = style as? AnyShapeStyle { self = erased } else { _base = style }
    }
}

/// A style drawn at reduced opacity.
internal struct _OpacityShapeStyle<Base: ShapeStyle>: ShapeStyle {
    var base: Base
    var opacity: Double
}

extension ShapeStyle {
    /// Returns the style with its opacity multiplied by `opacity`.
    public func opacity(_ opacity: Double) -> some ShapeStyle {
        _OpacityShapeStyle(base: self, opacity: opacity)
    }
}

extension ShapeStyle where Self == ForegroundStyle {
    public static var foreground: ForegroundStyle { ForegroundStyle() }
}

extension ShapeStyle where Self == BackgroundStyle {
    public static var background: BackgroundStyle { BackgroundStyle() }
}

extension ShapeStyle where Self == TintShapeStyle {
    public static var tint: TintShapeStyle { TintShapeStyle() }
}

extension ShapeStyle where Self == SeparatorShapeStyle {
    public static var separator: SeparatorShapeStyle { SeparatorShapeStyle() }
}

extension ShapeStyle where Self == SelectionShapeStyle {
    public static var selection: SelectionShapeStyle { SelectionShapeStyle() }
}

extension ShapeStyle where Self == HierarchicalShapeStyle {
    public static var primary: HierarchicalShapeStyle { .primary }
    public static var secondary: HierarchicalShapeStyle { .secondary }
    public static var tertiary: HierarchicalShapeStyle { .tertiary }
    public static var quaternary: HierarchicalShapeStyle { .quaternary }
    public static var quinary: HierarchicalShapeStyle { .quinary }
}

extension ShapeStyle where Self == Color {
    public static var red: Color { .red }
    public static var orange: Color { .orange }
    public static var yellow: Color { .yellow }
    public static var green: Color { .green }
    public static var mint: Color { .mint }
    public static var teal: Color { .teal }
    public static var cyan: Color { .cyan }
    public static var blue: Color { .blue }
    public static var indigo: Color { .indigo }
    public static var purple: Color { .purple }
    public static var pink: Color { .pink }
    public static var brown: Color { .brown }
    public static var white: Color { .white }
    public static var gray: Color { .gray }
    public static var black: Color { .black }
    public static var clear: Color { .clear }
}

/// How a shape's interior is determined and drawn.
public struct FillStyle: Equatable, Sendable {
    /// Whether the even-odd rule decides the interior, instead of non-zero winding.
    public var isEOFilled: Bool
    public var isAntialiased: Bool

    public init(eoFill: Bool = false, antialiased: Bool = true) {
        isEOFilled = eoFill
        isAntialiased = antialiased
    }
}

/// The width, ends, corners and dash pattern of a stroked line.
public struct StrokeStyle: Equatable, Sendable {
    public var lineWidth: CGFloat
    public var lineCap: CGLineCap
    public var lineJoin: CGLineJoin
    public var miterLimit: CGFloat
    public var dash: [CGFloat]
    public var dashPhase: CGFloat

    public init(
        lineWidth: CGFloat = 1,
        lineCap: CGLineCap = .butt,
        lineJoin: CGLineJoin = .miter,
        miterLimit: CGFloat = 10,
        dash: [CGFloat] = [CGFloat](),
        dashPhase: CGFloat = 0
    ) {
        self.lineWidth = lineWidth
        self.lineCap = lineCap
        self.lineJoin = lineJoin
        self.miterLimit = miterLimit
        self.dash = dash
        self.dashPhase = dashPhase
    }
}
