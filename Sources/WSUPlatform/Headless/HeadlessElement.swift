import Foundation

/// One element of the headless platform's tree. Everything set on it can be
/// read back; nothing is shown, and it is drawn only when asked for an image
/// of it (`renderImage`).
///
/// Coordinates follow the platform's rules: an element's frame is in its
/// parent's coordinates, its transform applies about the frame's top-left
/// corner after positioning, and a scroll element's content is moved by the
/// scroll offset. An element at the top of a window layer (the window's root,
/// a sheet, a popover) is placed by its layer, at the layer's origin in the
/// window's content coordinates, and its own frame origin is ignored there;
/// the top of a tree that is in no window is treated as sitting at its frame
/// origin in the window's content coordinates.
@MainActor
public class HeadlessElement: PlatformElement {
    public let kind: ElementKind
    public unowned let platform: HeadlessPlatform

    public private(set) weak var parent: HeadlessElement?
    /// Back to front.
    public private(set) var children: [HeadlessElement] = []

    /// Set on the element at the top of a window layer.
    weak var hostWindow: HeadlessWindow?
    /// Where that layer's origin is in the window's content coordinates.
    var hostOrigin: (@MainActor () -> CGPoint)?

    init(platform: HeadlessPlatform, kind: ElementKind) {
        self.platform = platform
        self.kind = kind
    }

    // MARK: Tree

    public func insertChild(_ child: any PlatformElement, at index: Int?) {
        guard let child = child as? HeadlessElement else {
            preconditionFailure("HeadlessElement.insertChild: \(type(of: child)) is not a headless element")
        }
        precondition(child !== self && !child.isAncestor(of: self),
                     "HeadlessElement.insertChild: inserting a \(child.kindName) into its own subtree")
        precondition(child.hostWindow == nil && child.hostOrigin == nil,
                     "HeadlessElement.insertChild: a window's root, a sheet or a shown popover cannot become a child")
        let oldWindow = child.headlessWindow
        if let oldParent = child.parent {
            oldParent.children.removeAll { $0 === child }
        }
        let position = index ?? children.count
        precondition(position >= 0 && position <= children.count,
                     "HeadlessElement.insertChild: index \(position) is out of range for \(children.count) children")
        children.insert(child, at: position)
        child.parent = self
        if let oldWindow, oldWindow !== headlessWindow { oldWindow.revalidateInteraction() }
    }

    public func removeFromParent() {
        guard let parent else { return }
        let oldWindow = headlessWindow
        parent.children.removeAll { $0 === self }
        self.parent = nil
        oldWindow?.revalidateInteraction()
    }

    public var window: (any PlatformWindow)? { headlessWindow }

    /// The open window showing the element, if any.
    public var headlessWindow: HeadlessWindow? {
        guard let window = topAncestor.hostWindow, !window.isClosed else { return nil }
        return window
    }

    /// The element at the top of this element's tree.
    public var topAncestor: HeadlessElement {
        var element = self
        while let parent = element.parent { element = parent }
        return element
    }

    /// Whether `other` is this element or one of its descendants.
    public func isAncestor(of other: HeadlessElement) -> Bool {
        var element: HeadlessElement? = other
        while let current = element {
            if current === self { return true }
            element = current.parent
        }
        return false
    }

    /// This element and everything under it, depth first, back to front.
    public var subtree: [HeadlessElement] {
        var result: [HeadlessElement] = [self]
        for child in children { result += child.subtree }
        return result
    }

    /// The first element of the subtree, depth first, that matches.
    public func first(where predicate: (HeadlessElement) -> Bool) -> HeadlessElement? {
        if predicate(self) { return self }
        for child in children {
            if let found = child.first(where: predicate) { return found }
        }
        return nil
    }

    // MARK: Geometry and appearance

    public var frame: CGRect = .zero
    public var transform: PlatformTransform = .identity
    public var opacity: Double = 1
    public var isHidden = false {
        didSet { if isHidden != oldValue { headlessWindow?.revalidateInteraction() } }
    }
    public var clip: PlatformPath?
    public var background: PlatformColor = .clear
    public var shadow: PlatformShadow?

    /// The element's own coordinate space: its frame's size at the origin.
    public var bounds: CGRect { CGRect(origin: .zero, size: frame.size) }

    public func convertToWindow(_ point: CGPoint) -> CGPoint {
        var p = point
        var element = self
        while true {
            p = element.pointInParent(p)
            guard let parent = element.parent else { break }
            let shift = parent.childCoordinateShift
            p = CGPoint(x: p.x - shift.x, y: p.y - shift.y)
            element = parent
        }
        let origin = element.hostOrigin?() ?? .zero
        return CGPoint(x: p.x + origin.x, y: p.y + origin.y)
    }

    /// Converts a point in the window's content coordinates to the element's,
    /// or nil when a transform on the way cannot be inverted.
    public func convertFromWindow(_ point: CGPoint) -> CGPoint? {
        var chain: [HeadlessElement] = []
        var element: HeadlessElement? = self
        while let current = element {
            chain.append(current)
            element = current.parent
        }
        let origin = chain[chain.count - 1].hostOrigin?() ?? .zero
        var p = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        for current in chain.reversed() {
            if let parent = current.parent {
                let shift = parent.childCoordinateShift
                p = CGPoint(x: p.x + shift.x, y: p.y + shift.y)
            }
            guard let local = current.pointFromParent(p) else { return nil }
            p = local
        }
        return p
    }

    /// Where the element's origin is in its parent's coordinates: its
    /// frame's origin, except at the top of a window layer, which its layer
    /// places.
    var originInParent: CGPoint {
        parent == nil && hostWindow != nil ? .zero : frame.origin
    }

    func pointInParent(_ p: CGPoint) -> CGPoint {
        let q = HeadlessGeometry.apply(transform, to: p)
        let origin = originInParent
        return CGPoint(x: origin.x + q.x, y: origin.y + q.y)
    }

    func pointFromParent(_ p: CGPoint) -> CGPoint? {
        guard let inverse = HeadlessGeometry.invert(transform) else { return nil }
        let origin = originInParent
        return HeadlessGeometry.apply(inverse, to: CGPoint(x: p.x - origin.x, y: p.y - origin.y))
    }

    /// How far the children's coordinate space is moved within this element:
    /// a child at `p` in that space is at `p - shift` here. Scroll elements
    /// shift by their offset.
    var childCoordinateShift: CGPoint { .zero }
    /// Whether children outside the element's bounds are cut off, for
    /// drawing and hit testing. Scroll elements clip to their viewport.
    var clipsChildrenToBounds: Bool { false }

    // MARK: Hit testing

    /// Whether the element counts for the press hit test: it has a context
    /// menu, or handlers that take presses (`InputHandlers.takePresses`), or
    /// is a control or a scroll element. Others are transparent to presses:
    /// they reach what is behind them, including the element's own children.
    public var takesPresses: Bool { contextMenu != nil || input.takePresses(tracksPointer: tracksPointer) }

    /// Whether the element tracks hover: it tracks the pointer and has an
    /// enter, exit or move handler. With `takesPresses`, what counts for the
    /// hover hit test.
    public var tracksHover: Bool { tracksPointer && input.trackHover }

    /// The deepest element of this subtree under a point in the parent's
    /// coordinates that `accepts` takes, children topmost first. Hidden,
    /// disabled and non-hit-testable elements are skipped with their
    /// subtrees, as are points outside an element's clip.
    func hitTest(_ pointInParent: CGPoint, accepting accepts: (HeadlessElement) -> Bool) -> HeadlessElement? {
        guard !isHidden, isHitTestable, isEnabled, let local = pointFromParent(pointInParent) else { return nil }
        if let clip, !HeadlessGeometry.path(clip, contains: local) { return nil }
        let inBounds = bounds.contains(local)
        if clipsChildrenToBounds && !inBounds { return nil }
        let shift = childCoordinateShift
        let childPoint = CGPoint(x: local.x + shift.x, y: local.y + shift.y)
        for child in children.reversed() {
            if let hit = child.hitTest(childPoint, accepting: accepts) { return hit }
        }
        return inBounds && accepts(self) ? self : nil
    }

    // MARK: Interaction

    public var isHitTestable = true
    public var isEnabled = true {
        didSet { if isEnabled != oldValue { headlessWindow?.revalidateInteraction() } }
    }
    public var cursor: PlatformCursor = .arrow
    /// The image of the last `setCursorImage`; nil means `cursor` is shown.
    public private(set) var cursorImage: (any PlatformImage)?
    /// The hot spot of the last `setCursorImage`, as given.
    public private(set) var cursorHotSpot: CGPoint = .zero
    public var tooltip: String?

    public func setCursorImage(_ image: (any PlatformImage)?, hotSpot: CGPoint) {
        cursorImage = image
        cursorHotSpot = hotSpot
    }
    public var input = InputHandlers()
    public var tracksPointer = false
    public var isFocusable = false {
        didSet { if isFocusable != oldValue { headlessWindow?.revalidateInteraction() } }
    }
    public var contextMenu: (any PlatformMenu)?
    public var accessibility = PlatformAccessibility()

    /// Neither the element nor an ancestor is hidden.
    public var isEffectivelyVisible: Bool {
        var element: HeadlessElement? = self
        while let current = element {
            if current.isHidden { return false }
            element = current.parent
        }
        return true
    }

    /// Neither the element nor an ancestor is disabled.
    public var isEffectivelyEnabled: Bool {
        var element: HeadlessElement? = self
        while let current = element {
            if !current.isEnabled { return false }
            element = current.parent
        }
        return true
    }

    /// Whether `focus()` would succeed: the element is focusable, enabled and
    /// visible (with its ancestors), and in an open window.
    public var canTakeFocus: Bool {
        isFocusable && isEffectivelyEnabled && isEffectivelyVisible && headlessWindow != nil
    }

    public var isFocused: Bool { headlessWindow?.focusedHeadlessElement === self }

    public func capturePointer() {
        headlessWindow?.capturedElement = self
    }

    public func releasePointer() {
        guard let window = headlessWindow, window.capturedElement === self else { return }
        window.endCapture()
    }

    /// The press the element handled, or the capture it held, was cancelled.
    func pointerWasCanceled() {
        input.pointerCanceled?()
    }

    @discardableResult
    public func focus() -> Bool {
        guard canTakeFocus, let window = headlessWindow else { return false }
        window.moveFocus(to: self)
        return true
    }

    /// Assistive technology invokes the element's default action. Calls
    /// `accessibilityActivated` when `accessibility.hasAction` is on, and
    /// returns whether it did.
    @discardableResult
    public func userActivatesAccessibility() -> Bool {
        guard accessibility.hasAction, let handler = input.accessibilityActivated else { return false }
        handler()
        return true
    }

    /// Assistive technology invokes the custom action with the name (the
    /// first of `accessibility.customActions` so named). Calls
    /// `accessibilityAction` with its index, and returns whether it did.
    @discardableResult
    public func userPerformsAccessibilityAction(named name: String) -> Bool {
        guard let index = accessibility.customActions.firstIndex(of: name),
              let handler = input.accessibilityAction else { return false }
        handler(index)
        return true
    }

    // MARK: Drag and drop

    public var dropHandlers: DropHandlers?

    /// Starts a drag the test then moves and drops through the returned
    /// session (`platform.activeDrag`), or through the window's pointer
    /// methods. Fails when the element is in no visible window, no pointer
    /// button is held, another drag is in progress, or there is nothing to
    /// drag. The promises are written only when the test drops the drag on
    /// another application (`HeadlessDragSession.dropOutside`). The drag owns
    /// the pointer: the press is cancelled, so the element that handled it, the
    /// capturing element and this element each get `pointerCanceled` once
    /// (after the pointer handler that started the drag returns), and none
    /// gets a `pointerUp`.
    public func beginDrag(items: [DataItem], promises: [FilePromise], preview: (any PlatformImage)?,
                          allowed: DragOperations, completion: @escaping @MainActor (DragOperations) -> Void) -> Bool {
        guard let window = headlessWindow, window.isVisible, !window.isMinimized, platform.activeDrag == nil,
              !platform.currentPointerButtons.isEmpty, !(items.isEmpty && promises.isEmpty), !allowed.isEmpty else {
            return false
        }
        let start = window.pointerLocation ?? convertToWindow(.zero)
        let session = HeadlessDragSession(platform: platform, items: items, promises: promises, allowed: allowed,
                                          preview: preview, source: self, completion: completion, window: window,
                                          location: start)
        platform.activeDrag = session
        window.pointerTakenByDrag(from: self)
        return true
    }

    // MARK: Verification

    /// Completes at once with nil: the headless platform draws nothing.
    public func render(_ completion: @escaping @MainActor (PlatformBitmap?) -> Void) {
        completion(nil)
    }

    /// How many times `renderImage` was called.
    public private(set) var renderImageCount = 0

    /// An image of the frame's size at `scale`: the element and its
    /// children drawn into pixels as HeadlessRendering.swift says (no text,
    /// no stock controls). An element with no area gives an image with no
    /// pixels.
    public func renderImage(scale: Double) -> (any PlatformImage)? {
        guard scale > 0 else { return nil }
        renderImageCount += 1
        return HeadlessImage(source: .elementRender(kind: kindName), size: frame.size, scale: scale,
                             pixels: HeadlessRendering.bitmap(of: self, scale: scale))
    }

    // MARK: Description

    /// The element's kind as text: "container", "text", "control.button".
    public var kindName: String {
        switch kind {
        case .container: return "container"
        case .text: return "text"
        case .shape: return "shape"
        case .image: return "image"
        case .canvas: return "canvas"
        case .swapChain: return "swapChain"
        case .scroll: return "scroll"
        case .control(let control): return "control.\(control)"
        }
    }

    /// An indented dump of the subtree, one element per line: kind, frame,
    /// content, and the flags worth noticing. For failure messages.
    public func describe() -> String {
        var lines: [String] = []
        appendDescription(to: &lines, depth: 0)
        return lines.joined(separator: "\n")
    }

    func appendDescription(to lines: inout [String], depth: Int) {
        let parts = [kindName, HeadlessGeometry.format(frame)] + descriptionDetails + descriptionFlags
        lines.append(String(repeating: "  ", count: depth) + parts.joined(separator: " "))
        for child in children { child.appendDescription(to: &lines, depth: depth + 1) }
    }

    /// What the element shows, for `describe()`.
    var descriptionDetails: [String] { [] }

    var descriptionFlags: [String] {
        var flags: [String] = []
        if isHidden { flags.append("hidden") }
        if !isEnabled { flags.append("disabled") }
        if !isHitTestable { flags.append("not-hit-testable") }
        if isFocused {
            flags.append("focused")
        } else if isFocusable {
            flags.append("focusable")
        }
        if tracksPointer { flags.append("tracks-pointer") }
        if let window = headlessWindow, window.capturedElement === self { flags.append("captures-pointer") }
        if opacity != 1 { flags.append("opacity=\(HeadlessGeometry.format(opacity))") }
        if !transform.isIdentity {
            let t = transform
            let values = [t.a, t.b, t.c, t.d, t.tx, t.ty].map(HeadlessGeometry.format).joined(separator: ", ")
            flags.append("transform=(\(values))")
        }
        if clip != nil { flags.append("clipped") }
        if cursorImage != nil {
            flags.append("cursor-image@\(HeadlessGeometry.format(cursorHotSpot))")
        } else if cursor != .arrow {
            flags.append("cursor=\(cursor)")
        }
        let handlers = inputHandlerNames
        if !handlers.isEmpty { flags.append("input=[\(handlers.joined(separator: ","))]") }
        if dropHandlers != nil { flags.append("drop-target") }
        if contextMenu != nil { flags.append("context-menu") }
        if let identifier = accessibility.identifier { flags.append("id=\(identifier)") }
        if let label = accessibility.label { flags.append("label=\(Self.quoted(label))") }
        return flags
    }

    private var inputHandlerNames: [String] {
        var names: [String] = []
        if input.pointerDown != nil { names.append("down") }
        if input.pointerUp != nil { names.append("up") }
        if input.pointerMoved != nil { names.append("moved") }
        if input.pointerEntered != nil { names.append("entered") }
        if input.pointerExited != nil { names.append("exited") }
        if input.pointerCanceled != nil { names.append("canceled") }
        if input.scrolled != nil { names.append("scrolled") }
        if input.magnified != nil { names.append("magnified") }
        if input.keyDown != nil { names.append("keyDown") }
        if input.keyUp != nil { names.append("keyUp") }
        if input.modifiersChanged != nil { names.append("modifiers") }
        if input.focusChanged != nil { names.append("focus") }
        if input.accessibilityActivated != nil { names.append("accessibility") }
        if input.accessibilityAction != nil { names.append("accessibilityAction") }
        return names
    }

    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t") + "\""
    }
}

// MARK: Text

@MainActor
public final class HeadlessTextElement: HeadlessElement, PlatformTextElement {
    public private(set) var runs: [TextRun] = []
    public private(set) var options = TextLayoutOptions()
    public var isSelectable = false

    /// The runs' text, joined.
    public var string: String { runs.map(\.text).joined() }

    init(platform: HeadlessPlatform) {
        super.init(platform: platform, kind: .text)
    }

    public func setText(_ runs: [TextRun], options: TextLayoutOptions) {
        self.runs = runs
        self.options = options
    }

    override var descriptionDetails: [String] {
        isSelectable ? [Self.quoted(string), "selectable"] : [Self.quoted(string)]
    }
}

// MARK: Shape

@MainActor
public final class HeadlessShapeElement: HeadlessElement, PlatformShapeElement {
    public private(set) var path = PlatformPath()
    public private(set) var fill: Paint?
    public private(set) var usesEvenOddFill = false
    public private(set) var stroke: Paint?
    public private(set) var strokeStyle = StrokeStyle()

    init(platform: HeadlessPlatform) {
        super.init(platform: platform, kind: .shape)
    }

    public func setShape(_ path: PlatformPath, fill: Paint?, usesEvenOddFill: Bool, stroke: Paint?,
                         strokeStyle: StrokeStyle) {
        self.path = path
        self.fill = fill
        self.usesEvenOddFill = usesEvenOddFill
        self.stroke = stroke
        self.strokeStyle = strokeStyle
    }

    override var descriptionDetails: [String] {
        var details = ["path(\(path.elements.count))"]
        if fill != nil { details.append("fill") }
        if stroke != nil { details.append("stroke=\(HeadlessGeometry.format(strokeStyle.lineWidth))") }
        return details
    }
}

// MARK: Image

@MainActor
public final class HeadlessImageElement: HeadlessElement, PlatformImageElement {
    public private(set) var image: (any PlatformImage)?
    public private(set) var interpolation: ImageInterpolation = .default
    public private(set) var tint: PlatformColor?

    init(platform: HeadlessPlatform) {
        super.init(platform: platform, kind: .image)
    }

    public func setImage(_ image: (any PlatformImage)?, interpolation: ImageInterpolation, tint: PlatformColor?) {
        self.image = image
        self.interpolation = interpolation
        self.tint = tint
    }

    override var descriptionDetails: [String] {
        guard let image else { return ["no-image"] }
        var details = [(image as? HeadlessImage)?.summary ?? "image\(HeadlessGeometry.format(image.size))"]
        if tint != nil { details.append("tinted") }
        return details
    }
}

// MARK: Canvas

@MainActor
public final class HeadlessCanvasElement: HeadlessElement, PlatformCanvasElement {
    /// The commands of the last `draw`.
    public private(set) var commands: [DrawCommand] = []
    /// The size of the last `draw`.
    public private(set) var canvasSize: CGSize = .zero
    /// How many times `draw` was called.
    public private(set) var drawCount = 0

    init(platform: HeadlessPlatform) {
        super.init(platform: platform, kind: .canvas)
    }

    public func draw(_ commands: [DrawCommand], size: CGSize) {
        self.commands = commands
        canvasSize = size
        drawCount += 1
    }

    /// A placeholder image of the canvas size, with no pixels. Nil for a
    /// canvas never drawn, or drawn with no area, which has no image (note 103).
    public func snapshot(scale: Double) -> (any PlatformImage)? {
        guard drawCount > 0, canvasSize.width > 0, canvasSize.height > 0, scale > 0 else { return nil }
        return HeadlessImage(source: .canvasSnapshot(commandCount: commands.count), size: canvasSize, scale: scale)
    }

    override var descriptionDetails: [String] { ["commands=\(commands.count)"] }
}

// MARK: Swap chain

@MainActor
public final class HeadlessSwapChainElement: HeadlessElement, PlatformSwapChainElement {
    public struct Configuration: Equatable, Sendable {
        public var pixelWidth: Int
        public var pixelHeight: Int
        public var dxgiFormat: UInt32
    }

    private nonisolated let lock = NSLock()
    private nonisolated(unsafe) var storedConfiguration: Configuration?

    init(platform: HeadlessPlatform) {
        super.init(platform: platform, kind: .swapChain)
    }

    /// Accepts any positive size. Any thread.
    public nonisolated func configure(pixelWidth: Int, pixelHeight: Int, dxgiFormat: UInt32) -> Bool {
        guard pixelWidth > 0, pixelHeight > 0 else { return false }
        lock.lock()
        storedConfiguration = Configuration(pixelWidth: pixelWidth, pixelHeight: pixelHeight, dxgiFormat: dxgiFormat)
        lock.unlock()
        return true
    }

    /// The last accepted configuration. Any thread.
    public nonisolated var configuration: Configuration? {
        lock.lock()
        defer { lock.unlock() }
        return storedConfiguration
    }

    /// Always nil: there is no Direct3D behind the headless platform.
    public nonisolated var nativeSwapChain: UnsafeMutableRawPointer? { nil }

    /// The swap chain last given to the element. It is only remembered:
    /// the headless platform shows nothing and does not retain it.
    public private(set) var swapChain: UnsafeMutableRawPointer?

    public func setSwapChain(_ swapChain: UnsafeMutableRawPointer?) {
        self.swapChain = swapChain
    }

    override var descriptionDetails: [String] {
        guard let configuration else { return ["unconfigured"] }
        return ["\(configuration.pixelWidth)x\(configuration.pixelHeight)"]
    }
}

// MARK: Scroll

/// A viewport onto its single child. The child's frame size is the
/// scrollable extent, and the child is shown moved up and left by the offset.
/// The offset stays between zero and the extent minus the viewport, and at
/// zero on an axis that does not scroll. Scroll elements take pointer input
/// over their whole viewport and clip their content to it.
///
/// `offsetChanged` for a call that moves the offset is called inside the
/// call (the seam allows it then or later). Every event the user scrolls
/// that moves the offset is one interaction, whatever its gesture phase.
@MainActor
public final class HeadlessScrollElement: HeadlessElement, PlatformScrollElement {
    public var offsetChanged: (@MainActor (CGPoint) -> Void)?
    public var interactionChanged: (@MainActor (Bool) -> Void)?
    public private(set) var scrollsHorizontally = false
    public private(set) var scrollsVertically = true
    public var showsHorizontalIndicator = true
    public var showsVerticalIndicator = true

    public var showsIndicators: Bool {
        get { showsHorizontalIndicator || showsVerticalIndicator }
        set {
            showsHorizontalIndicator = newValue
            showsVerticalIndicator = newValue
        }
    }
    public private(set) var offset: CGPoint = .zero
    /// Whether the last `setOffset` asked for animation.
    public private(set) var lastOffsetWasAnimated = false

    init(platform: HeadlessPlatform) {
        super.init(platform: platform, kind: .scroll)
    }

    public func setAxes(horizontal: Bool, vertical: Bool) {
        scrollsHorizontally = horizontal
        scrollsVertically = vertical
        moveOffset(to: offset)
    }

    /// Clamps the offset and calls `offsetChanged` when it moved: the comment
    /// on `offsetChanged` covers changes made by a call.
    public func setOffset(_ offset: CGPoint, animated: Bool) {
        lastOffsetWasAnimated = animated
        moveOffset(to: offset)
    }

    /// The largest offset on each axis for the current content and viewport.
    public var maximumOffset: CGPoint {
        let extent = children.first?.frame.size ?? .zero
        return CGPoint(x: scrollsHorizontally ? max(0, extent.width - frame.width) : 0,
                       y: scrollsVertically ? max(0, extent.height - frame.height) : 0)
    }

    func clamped(_ p: CGPoint) -> CGPoint {
        let limit = maximumOffset
        return CGPoint(x: min(max(0, p.x), limit.x), y: min(max(0, p.y), limit.y))
    }

    @discardableResult
    private func moveOffset(to target: CGPoint) -> Bool {
        let next = clamped(target)
        guard next != offset else { return false }
        offset = next
        offsetChanged?(next)
        return true
    }

    /// The user scrolls the content by a wheel or touchpad delta (positive y
    /// moves towards the start). When the offset can move, calls
    /// `interactionChanged(true)`, `offsetChanged`, `interactionChanged(false)`
    /// and returns true; at the limit it returns false and calls nothing.
    /// The element must be in a window, visible and enabled.
    @discardableResult
    public func userScrolls(by delta: CGSize) -> Bool {
        guard headlessWindow != nil, isEffectivelyVisible, isEffectivelyEnabled else { return false }
        let target = CGPoint(x: offset.x - delta.width, y: offset.y - delta.height)
        guard clamped(target) != offset else { return false }
        interactionChanged?(true)
        moveOffset(to: target)
        interactionChanged?(false)
        return true
    }

    override var childCoordinateShift: CGPoint { offset }
    override var clipsChildrenToBounds: Bool { true }
    override public var takesPresses: Bool { true }

    override var descriptionDetails: [String] {
        var axes: [String] = []
        if scrollsHorizontally { axes.append("h") }
        if scrollsVertically { axes.append("v") }
        return ["offset=\(HeadlessGeometry.format(offset))", "axes=\(axes.joined())"]
    }
}
