import Foundation
import ShimSupport
import WSUPlatform

// The Canvas leaf: a canvas element that shows what the renderer drew,
// recorded by a GraphicsContext and played back as the platform's drawing
// commands.

/// The node of a `Canvas`.
///
/// A canvas takes the space it is offered, like a shape. Its renderer runs
/// when the element is committed, never during layout: the first time, and
/// again after the node is updated (its parent made a new canvas value, or
/// the environment changed) or when its size changes. A commit with neither
/// draws nothing.
///
/// The symbols a canvas is given are not shown: the module declares no
/// `GraphicsContext` call that draws them. Whether the canvas is opaque, its
/// colour mode and asynchronous rendering are hints the platform's canvas
/// has no use for: it blends in sRGB on the main thread and composites with
/// alpha either way.
@MainActor
internal final class _CanvasNode<Symbols: View>: _ViewNode, _AccessibleLeaf {
    private var renderer: ((inout GraphicsContext, CGSize) -> Void)?
    private var needsDrawing = true
    private var drawnSize: CGSize?
    /// How many times the renderer has run, for tests.
    private(set) var renderCount = 0

    override func update(_ view: any View) {
        guard let canvas = view as? Canvas<Symbols> else { return }
        renderer = canvas.renderer
        needsDrawing = true
        // It takes what it is offered, whatever it draws.
        keepsLayout = true
    }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func makeElement(_ platform: any PlatformServices) -> any PlatformElement {
        platform.makeCanvas()
    }

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        updateAccessibility(of: element)
        guard needsDrawing || drawnSize != size, let canvas = element as? any PlatformCanvasElement,
              let renderer else { return }
        var context = GraphicsContext(environment: environment)
        renderer(&context, size)
        renderCount += 1
        canvas.draw(context._drawCommands(in: CGRect(origin: .zero, size: size)), size: size)
        needsDrawing = false
        drawnSize = size
    }

    /// A canvas is a drawing, and like a shape it is not an element of its
    /// own to assistive technology until it is given a label.
    var defaultAccessibility: PlatformAccessibility { PlatformAccessibility(role: .image, isHidden: true) }

    override var debugName: String { "Canvas" }
}

extension Canvas {
    @MainActor func _makeNode() -> _ViewNode { _CanvasNode<Symbols>() }
}

extension GraphicsContext {
    /// What the context recorded, as the platform's drawing commands for a
    /// canvas whose bounds are `bounds`.
    ///
    /// Each operation is drawn in its own saved state: its clips, its
    /// opacity, then its transform, so that a stroke's width is scaled as
    /// Core Graphics scales it. An operation with no clip, full opacity and
    /// no transform needs no saved state.
    @MainActor
    internal func _drawCommands(in bounds: CGRect) -> [DrawCommand] {
        var commands: [DrawCommand] = []
        for operation in _list.operations {
            let state: State
            let draw: DrawCommand
            switch operation {
            case .fill(let path, let shading, let style, let operationState):
                state = operationState
                draw = .fill(path._platformPath, shading._paint(in: state.environment), usesEvenOddRule: style.isEOFilled)
            case .stroke(let path, let shading, let style, let operationState):
                state = operationState
                draw = .stroke(path._platformPath, shading._paint(in: state.environment), style._platformStyle)
            }
            let isPlain = state.clips.isEmpty && state.opacity == 1 && state.transform == .identity
            if !isPlain { commands.append(.saveState) }
            for clip in state.clips {
                if clip.options.contains(.inverse) {
                    // The outside of the shape: the canvas with the shape cut
                    // out of it by the even-odd rule. A shape whose own parts
                    // overlap is cut by its even-odd interior.
                    var outside = Path(bounds)
                    outside.addPath(clip.path)
                    commands.append(.clip(outside._platformPath, usesEvenOddRule: true))
                } else {
                    commands.append(.clip(clip.path._platformPath, usesEvenOddRule: clip.style.isEOFilled))
                }
            }
            if state.opacity != 1 { commands.append(.setOpacity(state.opacity)) }
            if state.transform != .identity {
                let t = state.transform
                commands.append(.concatenate(PlatformTransform(a: Double(t.a), b: Double(t.b), c: Double(t.c),
                                                               d: Double(t.d), tx: Double(t.tx), ty: Double(t.ty))))
            }
            commands.append(draw)
            if !isPlain { commands.append(.restoreState) }
        }
        return commands
    }
}

extension GraphicsContext.Shading {
    /// What the shading paints with in an environment.
    @MainActor
    internal func _paint(in environment: EnvironmentValues) -> Paint {
        switch _storage {
        case .foreground:
            return .color(_foregroundColor(in: environment, level: 0))
        case .color(let color):
            return .color(color._resolve(in: environment))
        case .style(let style):
            return _resolvePaint(of: style, in: environment)
        case .backdrop:
            // The platform's canvas paints with colours and gradients; it
            // cannot read back what is drawn below.
            unimplemented("GraphicsContext.Shading.backdrop")
        }
    }
}
