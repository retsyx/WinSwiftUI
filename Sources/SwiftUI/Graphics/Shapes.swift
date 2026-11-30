import Foundation

/// Whether a shape is naturally filled, stroked or a separator.
public enum ShapeRole: Hashable, Sendable {
    case fill, stroke, separator
}

/// How a shape responds to a right-to-left layout direction.
public struct LayoutDirectionBehavior: Hashable, Sendable {
    internal let _mirrors: LayoutDirection?

    /// The shape is the same in both directions.
    public static let fixed = LayoutDirectionBehavior(_mirrors: nil)

    /// The shape is mirrored in a right-to-left layout.
    public static var mirrors: LayoutDirectionBehavior { .mirrors(in: .rightToLeft) }

    /// The shape is mirrored when the layout direction is `direction`.
    public static func mirrors(in direction: LayoutDirection) -> LayoutDirectionBehavior {
        LayoutDirectionBehavior(_mirrors: direction)
    }
}

/// A two-dimensional shape that can be drawn as a view.
nonisolated public protocol Shape: Sendable, Animatable, View {
    /// The outline of the shape in a rectangle.
    func path(in rect: CGRect) -> Path

    /// How the shape is drawn when it is used as a view without a style.
    static var role: ShapeRole { get }

    /// How the shape responds to the layout direction.
    var layoutDirectionBehavior: LayoutDirectionBehavior { get }

    /// The size the shape takes for a proposal.
    func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize
}

extension Shape {
    public static var role: ShapeRole { .fill }
    public var layoutDirectionBehavior: LayoutDirectionBehavior { .mirrors }

    /// A shape fills the space it is offered.
    public func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    /// A shape used as a view is filled with the foreground style.
    public var body: _ShapeView<Self, ForegroundStyle> {
        _ShapeView(shape: self, style: ForegroundStyle())
    }
}

/// A shape that can be inset to make a smaller version of itself.
nonisolated public protocol InsettableShape: Shape {
    /// The type of the inset shape.
    associatedtype InsetShape: InsettableShape

    /// Returns the shape with its edges moved inwards by `amount`.
    func inset(by amount: CGFloat) -> InsetShape
}

// MARK: - Shape views

/// A view that draws a shape.
nonisolated public protocol ShapeView<Content>: View {
    /// The type of shape the view draws.
    associatedtype Content: Shape

    /// The shape the view draws.
    var shape: Content { get }
}

/// A shape filled with a style.
public struct _ShapeView<Content: Shape, Style: ShapeStyle>: ShapeView, _PrimitiveView {
    public typealias Body = Never
    public var shape: Content
    public var style: Style
    public var fillStyle: FillStyle

    public init(shape: Content, style: Style, fillStyle: FillStyle = FillStyle()) {
        self.shape = shape
        self.style = style
        self.fillStyle = fillStyle
    }
}

/// A shape filled with a style, drawn over another shape view of the same shape.
public struct FillShapeView<Content: Shape, Style: ShapeStyle, Background: View>: ShapeView, _PrimitiveView {
    public typealias Body = Never
    public var shape: Content
    public var style: Style
    public var fillStyle: FillStyle
    public var background: Background

    public init(shape: Content, style: Style, fillStyle: FillStyle, background: Background) {
        self.shape = shape
        self.style = style
        self.fillStyle = fillStyle
        self.background = background
    }
}

/// A shape stroked along its outline, drawn over another shape view of the same shape.
public struct StrokeShapeView<Content: Shape, Style: ShapeStyle, Background: View>: ShapeView, _PrimitiveView {
    public typealias Body = Never
    public var shape: Content
    public var style: Style
    public var strokeStyle: StrokeStyle
    public var isAntialiased: Bool
    public var background: Background

    public init(shape: Content, style: Style, strokeStyle: StrokeStyle, isAntialiased: Bool, background: Background) {
        self.shape = shape
        self.style = style
        self.strokeStyle = strokeStyle
        self.isAntialiased = isAntialiased
        self.background = background
    }
}

/// A shape stroked inside its outline, drawn over another shape view of the same shape.
public struct StrokeBorderShapeView<Content: InsettableShape, Style: ShapeStyle, Background: View>: ShapeView, _PrimitiveView {
    public typealias Body = Never
    public var shape: Content
    public var style: Style
    public var strokeStyle: StrokeStyle
    public var isAntialiased: Bool
    public var background: Background

    public init(shape: Content, style: Style, strokeStyle: StrokeStyle, isAntialiased: Bool, background: Background) {
        self.shape = shape
        self.style = style
        self.strokeStyle = strokeStyle
        self.isAntialiased = isAntialiased
        self.background = background
    }
}

extension Shape {
    /// Fills the shape with a style.
    public func fill<S: ShapeStyle>(_ content: S = .foreground, style: FillStyle = FillStyle()) -> _ShapeView<Self, S> {
        _ShapeView(shape: self, style: content, fillStyle: style)
    }

    /// Strokes the shape's outline with a style.
    public func stroke<S: ShapeStyle>(
        _ content: S, style: StrokeStyle, antialiased: Bool = true
    ) -> StrokeShapeView<Self, S, EmptyView> {
        StrokeShapeView(shape: self, style: content, strokeStyle: style, isAntialiased: antialiased, background: EmptyView())
    }

    /// Strokes the shape's outline with a style and a line width.
    public func stroke<S: ShapeStyle>(
        _ content: S, lineWidth: CGFloat = 1, antialiased: Bool = true
    ) -> StrokeShapeView<Self, S, EmptyView> {
        stroke(content, style: StrokeStyle(lineWidth: lineWidth), antialiased: antialiased)
    }

    /// Returns the shape of this shape's stroked outline.
    public func stroke(style: StrokeStyle) -> some Shape {
        _StrokedShape(shape: self, style: style)
    }

    /// Returns the shape of this shape's outline stroked with a line width.
    public func stroke(lineWidth: CGFloat = 1) -> some Shape {
        _StrokedShape(shape: self, style: StrokeStyle(lineWidth: lineWidth))
    }
}

extension InsettableShape {
    /// Strokes a border of a style inside the shape's outline.
    public func strokeBorder<S: ShapeStyle>(
        _ content: S = .foreground, style: StrokeStyle, antialiased: Bool = true
    ) -> StrokeBorderShapeView<Self, S, EmptyView> {
        StrokeBorderShapeView(shape: self, style: content, strokeStyle: style, isAntialiased: antialiased, background: EmptyView())
    }

    /// Strokes a border of a style and a line width inside the shape's outline.
    public func strokeBorder<S: ShapeStyle>(
        _ content: S = .foreground, lineWidth: CGFloat = 1, antialiased: Bool = true
    ) -> StrokeBorderShapeView<Self, S, EmptyView> {
        strokeBorder(content, style: StrokeStyle(lineWidth: lineWidth), antialiased: antialiased)
    }
}

extension ShapeView {
    /// Fills the shape with a style, over what the view already draws.
    public func fill<S: ShapeStyle>(
        _ content: S = .foreground, style: FillStyle = FillStyle()
    ) -> FillShapeView<Content, S, Self> {
        FillShapeView(shape: shape, style: content, fillStyle: style, background: self)
    }

    /// Strokes the shape's outline, over what the view already draws.
    public func stroke<S: ShapeStyle>(
        _ content: S, style: StrokeStyle, antialiased: Bool = true
    ) -> StrokeShapeView<Content, S, Self> {
        StrokeShapeView(shape: shape, style: content, strokeStyle: style, isAntialiased: antialiased, background: self)
    }

    /// Strokes the shape's outline with a line width, over what the view already draws.
    public func stroke<S: ShapeStyle>(
        _ content: S, lineWidth: CGFloat = 1, antialiased: Bool = true
    ) -> StrokeShapeView<Content, S, Self> {
        stroke(content, style: StrokeStyle(lineWidth: lineWidth), antialiased: antialiased)
    }
}

extension ShapeView where Content: InsettableShape {
    /// Strokes a border inside the shape's outline, over what the view already draws.
    public func strokeBorder<S: ShapeStyle>(
        _ content: S = .foreground, style: StrokeStyle, antialiased: Bool = true
    ) -> StrokeBorderShapeView<Content, S, Self> {
        StrokeBorderShapeView(shape: shape, style: content, strokeStyle: style, isAntialiased: antialiased, background: self)
    }

    /// Strokes a border of a line width inside the shape's outline, over what
    /// the view already draws.
    public func strokeBorder<S: ShapeStyle>(
        _ content: S = .foreground, lineWidth: CGFloat = 1, antialiased: Bool = true
    ) -> StrokeBorderShapeView<Content, S, Self> {
        strokeBorder(content, style: StrokeStyle(lineWidth: lineWidth), antialiased: antialiased)
    }
}

/// The outline of a shape, stroked with a style, as a shape of its own.
internal struct _StrokedShape<Base: Shape>: Shape {
    var shape: Base
    var style: StrokeStyle

    func path(in rect: CGRect) -> Path {
        shape.path(in: rect).strokedPath(style)
    }
}

// MARK: - Built-in shapes

/// A rectangle that fills its frame.
public struct Rectangle: Shape {
    public init() {}
    public func path(in rect: CGRect) -> Path { Path(rect) }
}

extension Rectangle: InsettableShape {
    public func inset(by amount: CGFloat) -> some InsettableShape { _Inset(amount: amount) }

    internal struct _Inset: InsettableShape {
        var amount: CGFloat
        func path(in rect: CGRect) -> Path { Path(rect.insetBy(dx: amount, dy: amount)) }
        func inset(by amount: CGFloat) -> _Inset { _Inset(amount: self.amount + amount) }
    }
}

/// A rectangle with rounded corners that fills its frame.
public struct RoundedRectangle: Shape {
    public var cornerSize: CGSize
    public var style: RoundedCornerStyle

    public init(cornerSize: CGSize, style: RoundedCornerStyle = .continuous) {
        self.cornerSize = cornerSize
        self.style = style
    }

    public init(cornerRadius: CGFloat, style: RoundedCornerStyle = .continuous) {
        self.init(cornerSize: CGSize(width: cornerRadius, height: cornerRadius), style: style)
    }

    public func path(in rect: CGRect) -> Path {
        Path(roundedRect: rect, cornerSize: cornerSize, style: style)
    }

    public var animatableData: CGSize.AnimatableData {
        get { cornerSize.animatableData }
        set { cornerSize.animatableData = newValue }
    }
}

extension RoundedRectangle: InsettableShape {
    public func inset(by amount: CGFloat) -> some InsettableShape { _Inset(base: self, amount: amount) }

    internal struct _Inset: InsettableShape {
        var base: RoundedRectangle
        var amount: CGFloat

        func path(in rect: CGRect) -> Path {
            // Insetting keeps the corners concentric with the outer shape's.
            let size = CGSize(width: max(0, base.cornerSize.width - amount), height: max(0, base.cornerSize.height - amount))
            return Path(roundedRect: rect.insetBy(dx: amount, dy: amount), cornerSize: size, style: base.style)
        }

        func inset(by amount: CGFloat) -> _Inset { _Inset(base: base, amount: self.amount + amount) }
    }
}

/// A rectangle whose shorter sides are semicircles.
public struct Capsule: Shape {
    public var style: RoundedCornerStyle

    public init(style: RoundedCornerStyle = .continuous) { self.style = style }

    public func path(in rect: CGRect) -> Path {
        Path(roundedRect: rect, cornerRadius: min(rect.width, rect.height) / 2, style: style)
    }
}

extension Capsule: InsettableShape {
    public func inset(by amount: CGFloat) -> some InsettableShape { _Inset(style: style, amount: amount) }

    internal struct _Inset: InsettableShape {
        var style: RoundedCornerStyle
        var amount: CGFloat
        func path(in rect: CGRect) -> Path { Capsule(style: style).path(in: rect.insetBy(dx: amount, dy: amount)) }
        func inset(by amount: CGFloat) -> _Inset { _Inset(style: style, amount: self.amount + amount) }
    }
}

/// An ellipse inscribed in its frame.
public struct Ellipse: Shape {
    public init() {}
    public func path(in rect: CGRect) -> Path { Path(ellipseIn: rect) }
}

extension Ellipse: InsettableShape {
    public func inset(by amount: CGFloat) -> some InsettableShape { _Inset(amount: amount) }

    internal struct _Inset: InsettableShape {
        var amount: CGFloat
        func path(in rect: CGRect) -> Path { Path(ellipseIn: rect.insetBy(dx: amount, dy: amount)) }
        func inset(by amount: CGFloat) -> _Inset { _Inset(amount: self.amount + amount) }
    }
}

/// A circle centred in its frame, with the frame's shorter side as its diameter.
public struct Circle: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        Path(ellipseIn: Circle._square(in: rect))
    }

    /// A circle keeps its aspect ratio: it takes the shorter proposed side.
    public func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize {
        let side: CGFloat
        switch (proposal.width, proposal.height) {
        case let (width?, height?): side = min(width, height)
        case let (width?, nil): side = width
        case let (nil, height?): side = height
        case (nil, nil): side = proposal.replacingUnspecifiedDimensions().width
        }
        return CGSize(width: side, height: side)
    }

    internal static func _square(in rect: CGRect) -> CGRect {
        let side = min(rect.width, rect.height)
        return CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
    }
}

extension Circle: InsettableShape {
    public func inset(by amount: CGFloat) -> some InsettableShape { _Inset(amount: amount) }

    internal struct _Inset: InsettableShape {
        var amount: CGFloat
        func path(in rect: CGRect) -> Path {
            Path(ellipseIn: Circle._square(in: rect).insetBy(dx: amount, dy: amount))
        }
        func inset(by amount: CGFloat) -> _Inset { _Inset(amount: self.amount + amount) }
    }
}

/// A shape whose concrete type has been erased.
public struct AnyShape: Shape {
    internal let _base: any Shape

    public init<S: Shape>(_ shape: S) { _base = shape }

    public func path(in rect: CGRect) -> Path { _base.path(in: rect) }
    public func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize { _base.sizeThatFits(proposal) }
}
