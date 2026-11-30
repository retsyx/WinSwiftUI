import Foundation

// Leaf nodes: views with no children, which measure themselves.

/// The node of a `Text`.
@MainActor
internal final class _TextNode: _ViewNode {
    private(set) var string = ""
    private(set) var font: Font?

    override func update(_ view: any View) {
        guard let text = view as? Text else { return }
        string = text._plainString
        font = environment.font
        for case .font(let explicit?) in text._modifiers { font = explicit }
    }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        guard let host else { return .zero }
        return host.platform.measureText(string, font: font, lineLimit: environment.lineLimit, width: proposal.width)
    }

    override var debugName: String { "Text(\(string))" }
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
        minLength = (view as? Spacer)?.minLength ?? _defaultSpacing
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
}

extension Spacer {
    @MainActor func _makeNode() -> _ViewNode { _SpacerNode() }
}

/// The node of a `Divider`: a line one point thick, across its stack.
@MainActor
internal final class _DividerNode: _ViewNode {
    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        if stackOrientation == .horizontal {
            return CGSize(width: 1, height: proposal.height ?? 10)
        }
        return CGSize(width: proposal.width ?? 10, height: 1)
    }
}

extension Divider {
    @MainActor func _makeNode() -> _ViewNode { _DividerNode() }
}

/// The node of a view that is sized by a function of the proposal alone:
/// colours and shapes, which take the space they are offered.
@MainActor
internal final class _ProposalSizedNode: _ViewNode {
    private let read: (any View) -> ((ProposedViewSize) -> CGSize)?
    private var sizing: (ProposedViewSize) -> CGSize = { $0.replacingUnspecifiedDimensions() }
    private let name: String

    init(name: String, read: @escaping (any View) -> ((ProposedViewSize) -> CGSize)?) {
        self.name = name
        self.read = read
    }

    override func update(_ view: any View) {
        if let sizing = read(view) { self.sizing = sizing }
    }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        sizing(proposal)
    }

    override var debugName: String { name }
}

extension Color {
    @MainActor func _makeNode() -> _ViewNode {
        _ProposalSizedNode(name: "Color") { _ in { $0.replacingUnspecifiedDimensions() } }
    }
}

extension _ShapeView {
    @MainActor func _makeNode() -> _ViewNode {
        _ProposalSizedNode(name: "\(Content.self)") { view in
            guard let shapeView = view as? _ShapeView<Content, Style> else { return nil }
            let shape = shapeView.shape
            return { shape.sizeThatFits($0) }
        }
    }
}
