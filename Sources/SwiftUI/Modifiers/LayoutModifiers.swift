import Foundation

// MARK: - Modifier storage

internal struct _FrameModifier: _PrimitiveModifier {
    var width: CGFloat?
    var height: CGFloat?
    var alignment: Alignment
}

internal struct _FlexFrameModifier: _PrimitiveModifier {
    var minWidth: CGFloat?
    var idealWidth: CGFloat?
    var maxWidth: CGFloat?
    var minHeight: CGFloat?
    var idealHeight: CGFloat?
    var maxHeight: CGFloat?
    var alignment: Alignment
}

internal struct _PaddingModifier: _PrimitiveModifier {
    var edges: Edge.Set
    /// Explicit insets, or nil for the platform's default padding on `edges`.
    var insets: EdgeInsets?
}

internal struct _FixedSizeModifier: _PrimitiveModifier {
    var horizontal: Bool
    var vertical: Bool
}

internal struct _LayoutPriorityModifier: _PrimitiveModifier {
    var value: Double
}

internal struct _OffsetModifier: _PrimitiveModifier {
    var offset: CGSize
}

internal struct _PositionModifier: _PrimitiveModifier {
    var position: CGPoint
}

internal struct _AspectRatioModifier: _PrimitiveModifier {
    var aspectRatio: CGFloat?
    var contentMode: ContentMode
}

internal struct _SafeAreaIgnoringModifier: _PrimitiveModifier {
    var regions: SafeAreaRegions
    var edges: Edge.Set
}

internal struct _HiddenModifier: _PrimitiveModifier {}

internal struct _OpacityModifier: _PrimitiveModifier {
    var opacity: Double
}

internal struct _ShadowModifier: _PrimitiveModifier {
    var color: Color
    var radius: CGFloat
    var x: CGFloat
    var y: CGFloat
}

internal struct _ScaleEffectModifier: _PrimitiveModifier {
    var scale: CGSize
    var anchor: UnitPoint
}

internal struct _RotationEffectModifier: _PrimitiveModifier {
    var angle: Angle
    var anchor: UnitPoint
}

internal struct _ClipModifier<ClipShape: Shape>: _PrimitiveModifier {
    var shape: ClipShape
    var style: FillStyle
}

internal struct _ContentShapeModifier<ContentShape: Shape>: _PrimitiveModifier {
    var kinds: ContentShapeKinds
    var shape: ContentShape
    var eoFill: Bool
}

internal struct _AllowsHitTestingModifier: _PrimitiveModifier {
    var enabled: Bool
    /// How strongly the content is drawn: less than 1 for the label of a
    /// plain menu that is disabled.
    var opacity = 1.0
}

internal struct _ZIndexModifier: _PrimitiveModifier {
    var value: Double
}

/// Draws a view behind or in front of the content, aligned within its bounds.
internal struct _LayerModifier<Layer: View>: _PrimitiveModifier {
    enum Position { case background, overlay }
    var position: Position
    var layer: Layer
    var alignment: Alignment
}

/// Fills the content's bounds, or a shape inset in them, with a style, behind
/// or in front of the content.
internal struct _StyleLayerModifier<Style: ShapeStyle, LayerShape: Shape>: _PrimitiveModifier {
    var position: _LayerModifier<EmptyView>.Position
    var style: Style
    /// Nil fills the content's bounds, extended into `ignoredSafeAreaEdges`.
    var shape: LayerShape?
    var fillStyle: FillStyle
    var ignoredSafeAreaEdges: Edge.Set
}

internal struct _IdentityModifier<ID: Hashable>: _PrimitiveModifier {
    var id: ID
}

internal struct _TagModifier<Tag: Hashable>: _PrimitiveModifier {
    var tag: Tag
}

internal struct _CoordinateSpaceModifier: _PrimitiveModifier {
    var name: AnyHashable
}

/// The kinds of interaction a content shape applies to.
public struct ContentShapeKinds: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Hit testing.
    public static let interaction = ContentShapeKinds(rawValue: 1 << 0)
    /// The preview shown while dragging.
    public static let dragPreview = ContentShapeKinds(rawValue: 1 << 1)
    /// The preview shown with a context menu.
    public static let contextMenuPreview = ContentShapeKinds(rawValue: 1 << 2)
    /// The focus ring.
    public static let focusEffect = ContentShapeKinds(rawValue: 1 << 4)
    /// The accessibility element's outline.
    public static let accessibility = ContentShapeKinds(rawValue: 1 << 5)
}

// MARK: - Size and position

nonisolated extension View {
    /// Places the view in a frame of a fixed width, height or both.
    public func frame(width: CGFloat? = nil, height: CGFloat? = nil, alignment: Alignment = .center) -> some View {
        modifier(_FrameModifier(width: width, height: height, alignment: alignment))
    }

    /// Places the view in a frame whose size is flexible within limits.
    public func frame(
        minWidth: CGFloat? = nil, idealWidth: CGFloat? = nil, maxWidth: CGFloat? = nil,
        minHeight: CGFloat? = nil, idealHeight: CGFloat? = nil, maxHeight: CGFloat? = nil,
        alignment: Alignment = .center
    ) -> some View {
        modifier(_FlexFrameModifier(
            minWidth: minWidth, idealWidth: idealWidth, maxWidth: maxWidth,
            minHeight: minHeight, idealHeight: idealHeight, maxHeight: maxHeight, alignment: alignment))
    }

    /// Adds padding of explicit amounts on each edge.
    public func padding(_ insets: EdgeInsets) -> some View {
        modifier(_PaddingModifier(edges: .all, insets: insets))
    }

    /// Adds padding on some edges: a given amount, or the default if nil.
    public func padding(_ edges: Edge.Set = .all, _ length: CGFloat? = nil) -> some View {
        modifier(_PaddingModifier(edges: edges, insets: length.map { length in
            EdgeInsets(
                top: edges.contains(.top) ? length : 0, leading: edges.contains(.leading) ? length : 0,
                bottom: edges.contains(.bottom) ? length : 0, trailing: edges.contains(.trailing) ? length : 0)
        }))
    }

    /// Adds the same padding on every edge.
    public func padding(_ length: CGFloat) -> some View {
        padding(.all, length)
    }

    /// Fixes the view at its ideal size in both dimensions.
    public func fixedSize() -> some View {
        modifier(_FixedSizeModifier(horizontal: true, vertical: true))
    }

    /// Fixes the view at its ideal size in the given dimensions.
    public func fixedSize(horizontal: Bool, vertical: Bool) -> some View {
        modifier(_FixedSizeModifier(horizontal: horizontal, vertical: vertical))
    }

    /// Sets the priority with which the view's container gives it space.
    public func layoutPriority(_ value: Double) -> some View {
        modifier(_LayoutPriorityModifier(value: value))
    }

    /// Moves the view from where layout placed it.
    public func offset(_ offset: CGSize) -> some View {
        modifier(_OffsetModifier(offset: offset))
    }

    /// Moves the view from where layout placed it.
    public func offset(x: CGFloat = 0, y: CGFloat = 0) -> some View {
        modifier(_OffsetModifier(offset: CGSize(width: x, height: y)))
    }

    /// Centres the view on a point in its container's coordinate space.
    public func position(_ position: CGPoint) -> some View {
        modifier(_PositionModifier(position: position))
    }

    /// Centres the view on a point in its container's coordinate space.
    public func position(x: CGFloat = 0, y: CGFloat = 0) -> some View {
        modifier(_PositionModifier(position: CGPoint(x: x, y: y)))
    }

    /// Constrains the view to an aspect ratio; nil keeps the view's own.
    public func aspectRatio(_ aspectRatio: CGFloat? = nil, contentMode: ContentMode) -> some View {
        modifier(_AspectRatioModifier(aspectRatio: aspectRatio, contentMode: contentMode))
    }

    /// Constrains the view to the aspect ratio of a size.
    public func aspectRatio(_ aspectRatio: CGSize, contentMode: ContentMode) -> some View {
        modifier(_AspectRatioModifier(aspectRatio: aspectRatio.width / aspectRatio.height, contentMode: contentMode))
    }

    /// Scales the view to fit its container, keeping its aspect ratio.
    public func scaledToFit() -> some View {
        aspectRatio(contentMode: .fit)
    }

    /// Scales the view to fill its container, keeping its aspect ratio.
    public func scaledToFill() -> some View {
        aspectRatio(contentMode: .fill)
    }

    /// Lets the view extend into the safe area on the given edges.
    public func ignoresSafeArea(_ regions: SafeAreaRegions = .all, edges: Edge.Set = .all) -> some View {
        modifier(_SafeAreaIgnoringModifier(regions: regions, edges: edges))
    }

    /// Sets the order in which overlapping views are drawn.
    public func zIndex(_ value: Double) -> some View {
        modifier(_ZIndexModifier(value: value))
    }
}

// MARK: - Drawing

nonisolated extension View {
    /// Hides the view while keeping its place in layout.
    public func hidden() -> some View {
        modifier(_HiddenModifier())
    }

    /// Sets the view's opacity, from 0 to 1.
    public func opacity(_ opacity: Double) -> some View {
        modifier(_OpacityModifier(opacity: opacity))
    }

    /// Adds a shadow to what the view draws, offset by `x` and `y` and
    /// blurred by `radius`. As on a Mac without `compositingGroup()`, each
    /// shape, text, image and colour under the modifier casts its own.
    public func shadow(color: Color = Color(.sRGBLinear, white: 0, opacity: 0.33), radius: CGFloat,
                       x: CGFloat = 0, y: CGFloat = 0) -> some View {
        modifier(_ShadowModifier(color: color, radius: radius, x: x, y: y))
    }

    /// Scales the view's drawing about an anchor point.
    public func scaleEffect(_ scale: CGSize, anchor: UnitPoint = .center) -> some View {
        modifier(_ScaleEffectModifier(scale: scale, anchor: anchor))
    }

    /// Scales the view's drawing by the same factor in both dimensions.
    public func scaleEffect(_ s: CGFloat, anchor: UnitPoint = .center) -> some View {
        modifier(_ScaleEffectModifier(scale: CGSize(width: s, height: s), anchor: anchor))
    }

    /// Scales the view's drawing by a factor in each dimension.
    public func scaleEffect(x: CGFloat = 1.0, y: CGFloat = 1.0, anchor: UnitPoint = .center) -> some View {
        modifier(_ScaleEffectModifier(scale: CGSize(width: x, height: y), anchor: anchor))
    }

    /// Rotates the view's drawing about an anchor point.
    public func rotationEffect(_ angle: Angle, anchor: UnitPoint = .center) -> some View {
        modifier(_RotationEffectModifier(angle: angle, anchor: anchor))
    }

    /// Clips the view to a shape.
    public func clipShape<S: Shape>(_ shape: S, style: FillStyle = FillStyle()) -> some View {
        modifier(_ClipModifier(shape: shape, style: style))
    }

    /// Clips the view to its bounds.
    public func clipped(antialiased: Bool = false) -> some View {
        modifier(_ClipModifier(shape: Rectangle(), style: FillStyle(antialiased: antialiased)))
    }

    /// Clips the view to its bounds with rounded corners.
    public func cornerRadius(_ radius: CGFloat, antialiased: Bool = true) -> some View {
        modifier(_ClipModifier(shape: RoundedRectangle(cornerRadius: radius, style: .circular),
                               style: FillStyle(antialiased: antialiased)))
    }

    /// Sets the shape used for hit testing the view.
    public func contentShape<S: Shape>(_ shape: S, eoFill: Bool = false) -> some View {
        modifier(_ContentShapeModifier(kinds: .interaction, shape: shape, eoFill: eoFill))
    }

    /// Sets the shape used for the given kinds of interaction with the view.
    public func contentShape<S: Shape>(_ kind: ContentShapeKinds, _ shape: S, eoFill: Bool = false) -> some View {
        modifier(_ContentShapeModifier(kinds: kind, shape: shape, eoFill: eoFill))
    }

    /// Sets whether the view takes part in hit testing.
    public func allowsHitTesting(_ enabled: Bool) -> some View {
        modifier(_AllowsHitTestingModifier(enabled: enabled))
    }
}

// MARK: - Background and overlay

nonisolated extension View {
    /// Draws a view behind this one.
    @_disfavoredOverload
    public func background<Background: View>(_ background: Background, alignment: Alignment = .center) -> some View {
        modifier(_LayerModifier(position: .background, layer: background, alignment: alignment))
    }

    /// Draws views behind this one.
    public func background<V: View>(alignment: Alignment = .center, @ViewBuilder content: () -> V) -> some View {
        modifier(_LayerModifier(position: .background, layer: content(), alignment: alignment))
    }

    /// Fills the view's bounds with the environment's background style.
    public func background(ignoresSafeAreaEdges edges: Edge.Set = .all) -> some View {
        background(BackgroundStyle(), ignoresSafeAreaEdges: edges)
    }

    /// Fills the view's bounds with a style, behind the view.
    public func background<S: ShapeStyle>(_ style: S, ignoresSafeAreaEdges edges: Edge.Set = .all) -> some View {
        modifier(_StyleLayerModifier<S, Rectangle>(
            position: .background, style: style, shape: nil, fillStyle: FillStyle(), ignoredSafeAreaEdges: edges))
    }

    /// Fills a shape with the environment's background style, behind the view.
    public func background<S: Shape>(in shape: S, fillStyle: FillStyle = FillStyle()) -> some View {
        background(BackgroundStyle(), in: shape, fillStyle: fillStyle)
    }

    /// Fills a shape with a style, behind the view.
    public func background<S: ShapeStyle, T: Shape>(_ style: S, in shape: T, fillStyle: FillStyle = FillStyle()) -> some View {
        modifier(_StyleLayerModifier(
            position: .background, style: style, shape: shape, fillStyle: fillStyle, ignoredSafeAreaEdges: []))
    }

    /// Fills an insettable shape with the environment's background style, behind the view.
    public func background<S: InsettableShape>(in shape: S, fillStyle: FillStyle = FillStyle()) -> some View {
        background(BackgroundStyle(), in: shape, fillStyle: fillStyle)
    }

    /// Fills an insettable shape with a style, behind the view.
    public func background<S: ShapeStyle, T: InsettableShape>(
        _ style: S, in shape: T, fillStyle: FillStyle = FillStyle()
    ) -> some View {
        modifier(_StyleLayerModifier(
            position: .background, style: style, shape: shape, fillStyle: fillStyle, ignoredSafeAreaEdges: []))
    }

    /// Draws a view in front of this one.
    @_disfavoredOverload
    public func overlay<Overlay: View>(_ overlay: Overlay, alignment: Alignment = .center) -> some View {
        modifier(_LayerModifier(position: .overlay, layer: overlay, alignment: alignment))
    }

    /// Draws views in front of this one.
    public func overlay<V: View>(alignment: Alignment = .center, @ViewBuilder content: () -> V) -> some View {
        modifier(_LayerModifier(position: .overlay, layer: content(), alignment: alignment))
    }

    /// Fills the view's bounds with a style, in front of the view.
    public func overlay<S: ShapeStyle>(_ style: S, ignoresSafeAreaEdges edges: Edge.Set = .all) -> some View {
        modifier(_StyleLayerModifier<S, Rectangle>(
            position: .overlay, style: style, shape: nil, fillStyle: FillStyle(), ignoredSafeAreaEdges: edges))
    }

    /// Fills a shape with a style, in front of the view.
    public func overlay<S: ShapeStyle, T: Shape>(_ style: S, in shape: T, fillStyle: FillStyle = FillStyle()) -> some View {
        modifier(_StyleLayerModifier(
            position: .overlay, style: style, shape: shape, fillStyle: fillStyle, ignoredSafeAreaEdges: []))
    }

    /// Draws a border of a style inside the view's bounds.
    public func border<S: ShapeStyle>(_ content: S, width: CGFloat = 1) -> some View {
        overlay(Rectangle().strokeBorder(content, lineWidth: width))
    }
}

// MARK: - Identity

nonisolated extension View {
    /// Gives the view an explicit identity: a new ID makes it a new view.
    public func id<ID: Hashable>(_ id: ID) -> some View {
        modifier(_IdentityModifier(id: id))
    }

    /// Tags the view with a value, for a picker or other selecting container.
    public func tag<V: Hashable>(_ tag: V) -> some View {
        modifier(_TagModifier(tag: tag))
    }

    /// Names the view's coordinate space, for geometry to be resolved in.
    public func coordinateSpace<T: Hashable>(name: T) -> some View {
        modifier(_CoordinateSpaceModifier(name: AnyHashable(name)))
    }

    /// Names the view's coordinate space, for geometry to be resolved in.
    public func coordinateSpace(_ name: NamedCoordinateSpace) -> some View {
        modifier(_CoordinateSpaceModifier(name: name._name))
    }
}
