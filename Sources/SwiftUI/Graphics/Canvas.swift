import Foundation
import ShimSupport
import WSUCoreGraphics

/// Whether colours are blended in linear or gamma-encoded space.
public enum ColorRenderingMode: Hashable, Sendable {
    case nonLinear, linear, extendedLinear
}

/// A drawing destination for immediate-mode drawing, as passed to a `Canvas`
/// renderer. Drawing calls are recorded in order for the renderer to play back.
public struct GraphicsContext {
    /// How a path or other content is coloured.
    public struct Shading: Sendable {
        internal enum Storage: Sendable {
            case foreground
            case backdrop
            case color(Color)
            case style(AnyShapeStyle)
        }
        internal let _storage: Storage

        /// The foreground style of the canvas's environment.
        public static var foreground: Shading { Shading(_storage: .foreground) }

        /// What has already been drawn below.
        public static var backdrop: Shading { Shading(_storage: .backdrop) }

        public static func color(_ color: Color) -> Shading { Shading(_storage: .color(color)) }

        public static func color(
            _ colorSpace: Color.RGBColorSpace = .sRGB, red: Double, green: Double, blue: Double, opacity: Double = 1
        ) -> Shading {
            .color(Color(colorSpace, red: red, green: green, blue: blue, opacity: opacity))
        }

        public static func color(_ colorSpace: Color.RGBColorSpace = .sRGB, white: Double, opacity: Double = 1) -> Shading {
            .color(Color(colorSpace, white: white, opacity: opacity))
        }

        public static func style<S: ShapeStyle>(_ style: S) -> Shading {
            Shading(_storage: .style(AnyShapeStyle(style)))
        }
    }

    /// Options for clipping.
    public struct ClipOptions: OptionSet, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        /// Clips to the outside of the shape instead of the inside.
        public static let inverse = ClipOptions(rawValue: 1 << 0)
    }

    /// The drawing state that applies to one recorded operation.
    internal struct State {
        var opacity: Double
        var transform: CGAffineTransform
        var clips: [(path: Path, style: FillStyle, options: ClipOptions)]
    }

    internal enum Operation {
        case fill(Path, Shading, FillStyle, State)
        case stroke(Path, Shading, StrokeStyle, State)
    }

    /// The operations recorded by a context and the contexts copied from it.
    internal final class DisplayList {
        var operations: [Operation] = []
    }

    internal let _list: DisplayList
    internal var _clips: [(path: Path, style: FillStyle, options: ClipOptions)] = []

    /// The opacity applied to what the context draws.
    public var opacity: Double = 1

    /// The transform applied to what the context draws.
    public var transform: CGAffineTransform = .identity

    /// The environment of the canvas the context draws into.
    public var environment: EnvironmentValues

    internal init(environment: EnvironmentValues = EnvironmentValues()) {
        _list = DisplayList()
        self.environment = environment
    }

    private var state: State { State(opacity: opacity, transform: transform, clips: _clips) }

    /// Scales what is drawn from now on.
    public mutating func scaleBy(x: CGFloat, y: CGFloat) {
        transform = CGAffineTransform(a: x, b: 0, c: 0, d: y, tx: 0, ty: 0)._followed(by: transform)
    }

    /// Moves what is drawn from now on.
    public mutating func translateBy(x: CGFloat, y: CGFloat) {
        transform = CGAffineTransform(a: 1, b: 0, c: 0, d: 1, tx: x, ty: y)._followed(by: transform)
    }

    /// Rotates what is drawn from now on about the origin.
    public mutating func rotate(by angle: Angle) {
        let sine = CGFloat(sin(angle.radians)), cosine = CGFloat(cos(angle.radians))
        transform = CGAffineTransform(a: cosine, b: sine, c: -sine, d: cosine, tx: 0, ty: 0)._followed(by: transform)
    }

    /// Applies a further transform to what is drawn from now on.
    public mutating func concatenate(_ matrix: CGAffineTransform) {
        transform = matrix._followed(by: transform)
    }

    /// Limits drawing from now on to the inside of a path.
    public mutating func clip(to path: Path, style: FillStyle = FillStyle(), options: ClipOptions = ClipOptions()) {
        _clips.append((path.applying(transform), style, options))
    }

    /// Fills a path.
    public func fill(_ path: Path, with shading: Shading, style: FillStyle = FillStyle()) {
        _list.operations.append(.fill(path, shading, style, state))
    }

    /// Strokes a path with a stroke style.
    public func stroke(_ path: Path, with shading: Shading, style: StrokeStyle) {
        _list.operations.append(.stroke(path, shading, style, state))
    }

    /// Strokes a path with a line width.
    public func stroke(_ path: Path, with shading: Shading, lineWidth: CGFloat = 1) {
        stroke(path, with: shading, style: StrokeStyle(lineWidth: lineWidth))
    }

    /// Draws text centred on, or anchored at, a point.
    public func draw(_ text: Text, at point: CGPoint, anchor: UnitPoint = .center) {
        unimplemented()
    }

    /// Draws an image centred on, or anchored at, a point.
    public func draw(_ image: Image, at point: CGPoint, anchor: UnitPoint = .center) {
        unimplemented()
    }

    /// Draws a copy of the context's state into a new layer, composited when the closure returns.
    public func drawLayer(content: (inout GraphicsContext) throws -> Void) rethrows {
        var layer = self
        try content(&layer)
    }
}

/// A view that draws with immediate-mode drawing commands.
nonisolated public struct Canvas<Symbols: View>: View, _PrimitiveView {
    public typealias Body = Never

    /// The views the renderer can draw by tag.
    public var symbols: Symbols

    /// Draws the canvas's content into a context of a given size.
    public var renderer: (inout GraphicsContext, CGSize) -> Void

    /// Whether the canvas is fully opaque.
    public var isOpaque: Bool

    public var colorMode: ColorRenderingMode

    /// Whether the renderer may run off the main thread.
    public var rendersAsynchronously: Bool

    public init(
        opaque: Bool = false, colorMode: ColorRenderingMode = .nonLinear, rendersAsynchronously: Bool = false,
        renderer: @escaping (inout GraphicsContext, CGSize) -> Void, @ViewBuilder symbols: () -> Symbols
    ) {
        self.isOpaque = opaque
        self.colorMode = colorMode
        self.rendersAsynchronously = rendersAsynchronously
        self.renderer = renderer
        self.symbols = symbols()
    }
}

extension Canvas where Symbols == EmptyView {
    public nonisolated init(
        opaque: Bool = false, colorMode: ColorRenderingMode = .nonLinear, rendersAsynchronously: Bool = false,
        renderer: @escaping (inout GraphicsContext, CGSize) -> Void
    ) {
        self.isOpaque = opaque
        self.colorMode = colorMode
        self.rendersAsynchronously = rendersAsynchronously
        self.renderer = renderer
        self.symbols = EmptyView()
    }
}
