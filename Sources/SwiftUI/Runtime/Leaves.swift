import Foundation
import WSUPlatform

// Leaf nodes: views with no children, which measure themselves.

/// The node of a `Text`.
@MainActor
internal final class _TextNode: _ViewNode, _ElementNode {
    private(set) var string = ""
    private(set) var font: Font?
    /// The text as the platform measures and draws it.
    private(set) var resolved = _ResolvedText(runs: [], options: TextLayoutOptions(), font: nil)
    /// The text as it is measured: all of it, or for one that is not drawn
    /// what is enough to say where it is.
    private var measured = _ResolvedText(runs: [], options: TextLayoutOptions(), font: nil)
    /// Whether the text is drawn, and not only read by assistive technology
    /// (AccessibilityRepresentation.swift).
    private var isDrawn = true
    private var isSelectable = false
    private var pushed: (text: _ResolvedText, isSelectable: Bool)?
    /// What the platform answered for the text as it is, by width. An
    /// update that leaves the text as it was keeps them, so that a body
    /// evaluated again does not have all its text laid out again.
    private var sizes: [(width: CGFloat?, size: CGSize)] = []
    private var baselines: [(width: CGFloat, first: CGFloat, last: CGFloat)] = []
    private static let measurementLimit = 16

    override func update(_ view: any View) {
        guard let text = view as? Text else { return }
        let previous = resolved
        resolved = text._resolve(in: environment)
        isDrawn = !environment._isAccessibilityRepresentation
        keepsLayout = resolved == previous
        if !keepsLayout {
            measured = isDrawn ? resolved : resolved.prefix(resolved.options.lineLimit.map { 200 * max(1, $0) } ?? 1000)
            sizes.removeAll()
            baselines.removeAll()
        }
        string = resolved.string
        font = resolved.font
        isSelectable = environment._textSelectionEnabled
    }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        guard let host else { return .zero }
        if let known = sizes.first(where: { $0.width == proposal.width }) { return known.size }
        let size = wholePixels(host.platform.measureText(measured, width: proposal.width), within: proposal.width)
        if sizes.count == Self.measurementLimit { sizes.removeFirst(Self.measurementLimit / 2) }
        sizes.append((proposal.width, size))
        return size
    }

    /// The size of text in whole pixels, as SwiftUI gives it, and no wider
    /// than it was told to be.
    private func wholePixels(_ size: CGSize, within width: CGFloat?) -> CGSize {
        let scale = environment.displayScale
        func up(_ length: CGFloat) -> CGFloat { (length * scale - 0.001).rounded(.up) / scale }
        return CGSize(width: max(size.width, min(up(size.width), width ?? .infinity)), height: up(size.height))
    }

    /// Text sets its two baselines; every other guide has its default.
    override func explicitGuide(_ key: _GuideKey, for size: CGSize) -> CGFloat? {
        let isFirst = key == _GuideKey(VerticalAlignment.firstTextBaseline)
        guard isFirst || key == _GuideKey(VerticalAlignment.lastTextBaseline), let host else { return nil }
        if let known = baselines.first(where: { $0.width == size.width }) { return isFirst ? known.first : known.last }
        let found = host.platform.textBaselines(measured, width: size.width)
        if baselines.count == Self.measurementLimit { baselines.removeFirst(Self.measurementLimit / 2) }
        baselines.append((size.width, found.first, found.last))
        return isFirst ? found.first : found.last
    }

    func makeElement(_ platform: any PlatformServices) -> any PlatformElement {
        isDrawn ? platform.makeText() : platform.makeContainer()
    }

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        updateAccessibility(of: element)
        guard let element = element as? any PlatformTextElement else { return }
        if pushed?.text != resolved {
            element.setText(resolved.runs, options: resolved.options)
        }
        if pushed?.isSelectable != isSelectable {
            element.isSelectable = isSelectable
        }
        pushed = (resolved, isSelectable)
    }

    override var debugName: String { "Text(\(string))" }
}

extension _Platform {
    /// Without font metrics, a line's baseline is taken to be four fifths of
    /// the way down it. A platform that knows the font's ascent replaces this.
    func textBaselines(_ string: String, font: Font?, lineLimit: Int?, width: CGFloat?) -> (first: CGFloat, last: CGFloat) {
        let line = measureText("x", font: font, lineLimit: 1, width: nil).height
        let height = measureText(string, font: font, lineLimit: lineLimit, width: width).height
        return (first: line * 0.8, last: max(line, height) - line * 0.2)
    }

    func measureText(_ text: _ResolvedText, width: CGFloat?) -> CGSize {
        measureText(text.string, font: text.font, lineLimit: text.options.lineLimit, width: width)
    }

    func textBaselines(_ text: _ResolvedText, width: CGFloat?) -> (first: CGFloat, last: CGFloat) {
        textBaselines(text.string, font: text.font, lineLimit: text.options.lineLimit, width: width)
    }
}

extension Text {
    @MainActor func _makeNode() -> _ViewNode { _TextNode() }
}

/// The node of a `Spacer`: it takes what it is offered along its stack's
/// axis, down to its minimum length, and nothing across it.
@MainActor
internal final class _SpacerNode: _ViewNode {
    private var minLength = _defaultSpacing

    override func update(_ view: any View) {
        let previous = minLength
        minLength = (view as? Spacer)?.minLength ?? _defaultSpacing
        keepsLayout = minLength == previous
    }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        let width = max(minLength, proposal.width ?? minLength)
        let height = max(minLength, proposal.height ?? minLength)
        switch stackOrientation {
        case .horizontal?: return CGSize(width: width, height: 0)
        case .vertical?: return CGSize(width: 0, height: height)
        case nil: return CGSize(width: width, height: height)
        }
    }

    // A spacer supplies the gap itself, so it asks for none around it.
    override var spacing: ViewSpacing { .zero }

    /// A spacer has the room that the stack's other views leave: a long text
    /// beside one wraps where the spacer's least length begins. Apple does
    /// not say so; it is how a row of a text and a spacer looks on a Mac.
    override var layoutPriority: Double { -.infinity }
}

extension Spacer {
    @MainActor func _makeNode() -> _ViewNode { _SpacerNode() }
}

/// The node of a `Divider`: a line one point thick, across its stack, in
/// the separator colour.
@MainActor
internal final class _DividerNode: _ViewNode, _ElementNode {
    private var color = PlatformColor.clear
    private var pushed: (size: CGSize, color: PlatformColor)?

    override func update(_ view: any View) {
        color = _resolveColor(of: SeparatorShapeStyle(), in: environment, level: 0)
        // Its size follows its stack's axis alone.
        keepsLayout = true
    }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        if stackOrientation == .horizontal {
            return CGSize(width: 1, height: proposal.height ?? 10)
        }
        return CGSize(width: proposal.width ?? 10, height: 1)
    }

    func makeElement(_ platform: any PlatformServices) -> any PlatformElement {
        platform.makeShape()
    }

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        updateAccessibility(of: element)
        guard let element = element as? any PlatformShapeElement else { return }
        if let pushed, pushed.size == size, pushed.color == color { return }
        element.setShape(.rect(CGRect(origin: .zero, size: size)), fill: .color(color), usesEvenOddFill: false,
                         stroke: nil, strokeStyle: WSUPlatform.StrokeStyle())
        pushed = (size, color)
    }
}

extension Divider {
    @MainActor func _makeNode() -> _ViewNode { _DividerNode() }
}

/// What a shape node draws: an outline for a size, filled or stroked with a
/// style. Read from the node's view on every update.
internal struct _ShapeDrawing {
    /// The size the shape takes for a proposal.
    var sizing: (ProposedViewSize) -> CGSize = { $0.replacingUnspecifiedDimensions() }
    /// The outline in a rectangle the size of the node, at the origin.
    var path: (CGRect) -> Path = { Path($0) }
    var fill: (any ShapeStyle)?
    var fillStyle = FillStyle()
    var stroke: (any ShapeStyle)?
    var strokeStyle = StrokeStyle()
    /// The shape whose `sizeThatFits(_:)` `sizing` asks, so that a new
    /// drawing can be told to size as the last did. Nil for one that takes
    /// what it is offered.
    var shape: Any?
}

/// The node of a view that draws one outline: colours, which fill the space
/// they are offered, and shapes filled or stroked with a style.
@MainActor
internal final class _ShapeNode: _ViewNode, _ElementNode {
    private let read: (any View) -> _ShapeDrawing?
    private var drawing = _ShapeDrawing()
    private var fill: Paint?
    private var stroke: Paint?
    private let name: String

    private struct Pushed: Equatable {
        var path: PlatformPath
        var fill: Paint?
        var isEOFilled: Bool
        var stroke: Paint?
        var strokeStyle: WSUPlatform.StrokeStyle
    }

    private var pushed: Pushed?

    init(name: String, read: @escaping (any View) -> _ShapeDrawing?) {
        self.name = name
        self.read = read
    }

    override func update(_ view: any View) {
        let previous = drawing.shape
        if let drawing = read(view) { self.drawing = drawing }
        switch (previous, drawing.shape) {
        case (nil, nil): keepsLayout = true
        case let (old?, new?): keepsLayout = _isSameValue(old, new)
        default: keepsLayout = false
        }
        fill = drawing.fill.map { _resolvePaint(of: $0, in: environment) }
        stroke = drawing.stroke.map { _resolvePaint(of: $0, in: environment) }
    }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        drawing.sizing(proposal)
    }

    func makeElement(_ platform: any PlatformServices) -> any PlatformElement {
        platform.makeShape()
    }

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        updateAccessibility(of: element)
        guard let element = element as? any PlatformShapeElement else { return }
        let path = drawing.path(CGRect(origin: .zero, size: size))._platformPath
        let next = Pushed(path: path, fill: fill, isEOFilled: drawing.fillStyle.isEOFilled, stroke: stroke,
                          strokeStyle: drawing.strokeStyle._platformStyle)
        guard next != pushed else { return }
        element.setShape(next.path, fill: next.fill, usesEvenOddFill: next.isEOFilled, stroke: next.stroke,
                         strokeStyle: next.strokeStyle)
        pushed = next
    }

    override var debugName: String { name }
}

extension Color {
    @MainActor func _makeNode() -> _ViewNode {
        _ShapeNode(name: "Color") { view in
            guard let color = view as? Color else { return nil }
            return _ShapeDrawing(fill: color)
        }
    }
}

extension _ShapeView {
    @MainActor func _makeNode() -> _ViewNode {
        _ShapeNode(name: "\(Content.self)") { view in
            guard let shapeView = view as? _ShapeView<Content, Style> else { return nil }
            let shape = shapeView.shape
            return _ShapeDrawing(sizing: { shape.sizeThatFits($0) }, path: { shape.path(in: $0) },
                                 fill: shapeView.style, fillStyle: shapeView.fillStyle, shape: shape)
        }
    }
}

/// A shape's outline stroked with a style. The leaf the stroking shape views
/// are built from.
internal struct _StrokedShapeLeaf<Content: Shape, Style: ShapeStyle>: View, _PrimitiveView {
    typealias Body = Never
    var shape: Content
    var style: Style
    var strokeStyle: StrokeStyle

    @MainActor func _makeNode() -> _ViewNode {
        _ShapeNode(name: "\(Content.self)") { view in
            guard let leaf = view as? _StrokedShapeLeaf<Content, Style> else { return nil }
            let shape = leaf.shape
            return _ShapeDrawing(sizing: { shape.sizeThatFits($0) }, path: { shape.path(in: $0) },
                                 stroke: leaf.style, strokeStyle: leaf.strokeStyle, shape: shape)
        }
    }
}

// The shape views that draw over another shape view of the same shape
// (`Circle().fill(.red).stroke(.black)`): the view underneath, then this
// one's fill or stroke, in the same frame.

extension FillShapeView {
    @MainActor func _makeNode() -> _ViewNode {
        _ContentNode { view in
            guard let layered = view as? FillShapeView<Content, Style, Background> else { return nil }
            return ZStack {
                layered.background
                _ShapeView(shape: layered.shape, style: layered.style, fillStyle: layered.fillStyle)
            }
        }
    }
}

extension StrokeShapeView {
    @MainActor func _makeNode() -> _ViewNode {
        _ContentNode { view in
            guard let layered = view as? StrokeShapeView<Content, Style, Background> else { return nil }
            return ZStack {
                layered.background
                _StrokedShapeLeaf(shape: layered.shape, style: layered.style, strokeStyle: layered.strokeStyle)
            }
        }
    }
}

extension StrokeBorderShapeView {
    @MainActor func _makeNode() -> _ViewNode {
        _ContentNode { view in
            guard let layered = view as? StrokeBorderShapeView<Content, Style, Background> else { return nil }
            // A border is stroked inside the outline: along the shape inset
            // by half the line's width.
            return ZStack {
                layered.background
                _StrokedShapeLeaf(shape: layered.shape.inset(by: layered.strokeStyle.lineWidth / 2), style: layered.style,
                                  strokeStyle: layered.strokeStyle)
            }
        }
    }
}
