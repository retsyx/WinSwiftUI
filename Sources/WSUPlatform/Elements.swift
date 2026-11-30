import Foundation

// What the shim draws with and takes input from: a tree of elements, each
// positioned by frame in its parent's coordinates.
//
// The shim owns layout. A platform never moves or sizes an element on its
// own; the one layout service it provides is measurement, of text and of
// stock controls.
//
// Everything here is used on the main actor, which is the platform's UI
// thread, unless marked `nonisolated`.

public enum ElementKind: Hashable, Sendable {
    /// An empty container.
    case container
    case text
    case shape
    case image
    /// A surface the shim draws into with a list of commands.
    case canvas
    /// A Direct3D swap chain, for the Metal shim.
    case swapChain
    /// A viewport onto a larger child, with scroll bars.
    case scroll
    case control(ControlKind)
}

public enum ControlKind: Int32, Sendable {
    case button
    /// A switch.
    case toggle
    case checkBox
    case slider
    /// One line of editable text.
    case textField
    /// Many lines of editable text.
    case textEditor
    case secureField
    /// A drop-down list.
    case picker
    case segmented
    case progress
    case colorWell
    case stepper
}

/// Handlers for input on an element. A handler that returns `Bool` reports
/// whether it handled the event; an unhandled pointer or key event continues
/// to the parent element.
public struct InputHandlers {
    public var pointerDown: (@MainActor (PointerEvent) -> Bool)?
    public var pointerUp: (@MainActor (PointerEvent) -> Bool)?
    /// Moves with no button held arrive only while `tracksPointer` is on.
    public var pointerMoved: (@MainActor (PointerEvent) -> Bool)?
    public var pointerEntered: (@MainActor (PointerEvent) -> Void)?
    public var pointerExited: (@MainActor (PointerEvent) -> Void)?
    /// A press the element handled, or a capture it holds, ended without a
    /// release reaching it: a drag started from the element, the element
    /// left its window or was hidden or disabled, or its window was
    /// minimized, hidden or closed. The element that handled the press
    /// hears this once; so does the capturing element, if it is a different
    /// one; and so does the source of a drag, even if it did neither. The
    /// release of a cancelled press reaches no element. When a pointer
    /// handler causes the cancel, it is delivered after that handler returns.
    public var pointerCanceled: (@MainActor () -> Void)?
    public var scrolled: (@MainActor (ScrollEvent) -> Bool)?
    public var magnified: (@MainActor (MagnifyEvent) -> Bool)?
    public var keyDown: (@MainActor (KeyEvent) -> Bool)?
    public var keyUp: (@MainActor (KeyEvent) -> Bool)?
    public var modifiersChanged: (@MainActor (Modifiers) -> Void)?
    public var focusChanged: (@MainActor (Bool) -> Void)?
    /// Assistive technology invoked the element's default action.
    public var accessibilityActivated: (@MainActor () -> Void)?

    public init() {}

    /// Whether no handler is set.
    public var isEmpty: Bool {
        pointerDown == nil && pointerUp == nil && pointerMoved == nil && pointerEntered == nil
            && pointerExited == nil && pointerCanceled == nil && scrolled == nil && magnified == nil
            && keyDown == nil && keyUp == nil
            && modifiersChanged == nil && focusChanged == nil && accessibilityActivated == nil
    }
}

/// A drag passing over, or dropped on, an element.
@MainActor
public protocol PlatformDragSession: AnyObject {
    /// The types the drag offers.
    var types: [String] { get }
    /// The dragged data in one of its types. For some sources this is
    /// available only while the drop is being handled.
    func data(forType type: String) -> Data?
}

/// Handlers that make an element a drop target. `location` is in the
/// element's coordinates. `entered` and `updated` return the operation the
/// element would perform, which the user sees as the cursor's badge.
public struct DropHandlers {
    public var entered: (@MainActor (any PlatformDragSession, CGPoint, DragOperations) -> DragOperations)?
    public var updated: (@MainActor (any PlatformDragSession, CGPoint, DragOperations) -> DragOperations)?
    public var exited: (@MainActor (any PlatformDragSession) -> Void)?
    /// Returns whether the drop was accepted.
    public var dropped: (@MainActor (any PlatformDragSession, CGPoint, DragOperations) -> Bool)?
    /// The drag ended, whether or not it was dropped here.
    public var ended: (@MainActor () -> Void)?

    public init() {}
}

/// One element of the platform's tree.
@MainActor
public protocol PlatformElement: AnyObject {
    var kind: ElementKind { get }

    // MARK: Tree

    /// Inserts `child` among this element's children, removing it from any
    /// previous parent. Later children draw above earlier ones. A nil index appends.
    func insertChild(_ child: any PlatformElement, at index: Int?)
    func removeFromParent()
    /// The window showing the element, if any.
    var window: (any PlatformWindow)? { get }

    // MARK: Geometry and appearance

    /// The element's frame in its parent's coordinates.
    var frame: CGRect { get set }
    /// Applied about the frame's top-left corner, after positioning.
    var transform: PlatformTransform { get set }
    var opacity: Double { get set }
    var isHidden: Bool { get set }
    /// Clips the element and its children to a path in its own coordinates.
    var clip: PlatformPath? { get set }
    /// A fill behind a container's children. Clear for none.
    var background: PlatformColor { get set }
    var shadow: PlatformShadow? { get set }
    /// Converts a point in the element's coordinates to its window's content coordinates.
    func convertToWindow(_ point: CGPoint) -> CGPoint

    // MARK: Interaction

    /// Whether the element takes pointer input. When false, input passes to
    /// whatever is behind it.
    var isHitTestable: Bool { get set }
    /// A disabled control is dimmed and takes no input.
    var isEnabled: Bool { get set }
    var cursor: PlatformCursor { get set }
    /// A cursor drawn from an image, with `hotSpot` in the image's points
    /// from its top left. Nil goes back to `cursor`.
    func setCursorImage(_ image: (any PlatformImage)?, hotSpot: CGPoint)
    /// Hover text.
    var tooltip: String? { get set }
    var input: InputHandlers { get set }
    /// Delivers pointer moves, enters and exits even when no button is held.
    var tracksPointer: Bool { get set }
    /// Routes all pointer events to the element until the button comes up.
    func capturePointer()
    func releasePointer()
    var isFocusable: Bool { get set }
    /// Returns false when the element could not take keyboard focus: it
    /// must be focusable, enabled, visible and in a window. The window need
    /// not be shown or active: the element takes focus at once and keeps it
    /// when the window is shown.
    @discardableResult func focus() -> Bool
    /// Shown when the user releases the secondary button over the element
    /// or anything inside it that has no context menu of its own, provided
    /// no handler handled the press or the release.
    var contextMenu: (any PlatformMenu)? { get set }
    var accessibility: PlatformAccessibility { get set }

    // MARK: Drag and drop

    /// Set to make the element a drop target.
    var dropHandlers: DropHandlers? { get set }
    /// Starts dragging data out of the element, from within a pointer
    /// handler. `completion` reports the operation the target performed.
    /// Returns false when the drag could not start. Once it has started the
    /// drag owns the pointer: the element gets `pointerCanceled` and no
    /// `pointerUp`.
    func beginDrag(items: [DataItem], preview: (any PlatformImage)?, allowed: DragOperations,
                   completion: @escaping @MainActor (DragOperations) -> Void) -> Bool

    // MARK: Verification

    /// Renders the element and its children as the platform would show them.
    /// This is how UI output is checked: a screen capture cannot see WinUI
    /// content. Swap-chain content is not included.
    func render(_ completion: @escaping @MainActor (PlatformBitmap?) -> Void)
}

/// Text drawn in place.
@MainActor
public protocol PlatformTextElement: PlatformElement {
    func setText(_ runs: [TextRun], options: TextLayoutOptions)
    /// Whether the user can select and copy the text.
    var isSelectable: Bool { get set }
}

/// A filled and/or stroked path.
@MainActor
public protocol PlatformShapeElement: PlatformElement {
    func setShape(_ path: PlatformPath, fill: Paint?, usesEvenOddFill: Bool, stroke: Paint?, strokeStyle: StrokeStyle)
}

@MainActor
public protocol PlatformImageElement: PlatformElement {
    /// The image is stretched to the element's frame; aspect handling is the
    /// shim's job. A tint recolours template images and symbols.
    func setImage(_ image: (any PlatformImage)?, interpolation: ImageInterpolation, tint: PlatformColor?)
}

/// One step of drawing on a canvas.
public enum DrawCommand {
    case saveState
    case restoreState
    case concatenate(PlatformTransform)
    case clip(PlatformPath, usesEvenOddRule: Bool)
    case setOpacity(Double)
    case fill(PlatformPath, Paint, usesEvenOddRule: Bool)
    case stroke(PlatformPath, Paint, StrokeStyle)
    case image(any PlatformImage, in: CGRect, interpolation: ImageInterpolation, tint: PlatformColor?)
    case text([TextRun], options: TextLayoutOptions, in: CGRect)
}

/// A surface that shows the result of a list of drawing commands. This backs
/// SwiftUI's `Canvas`, `NSView.draw(_:)` and bitmap graphics contexts.
@MainActor
public protocol PlatformCanvasElement: PlatformElement {
    /// Replaces what the canvas shows. `size` is the canvas size in points.
    func draw(_ commands: [DrawCommand], size: CGSize)
    /// Renders the current commands into an image without showing them. The
    /// canvas need not be in a window. `scale` is pixels per point.
    func snapshot(scale: Double) -> (any PlatformImage)?
}

/// A surface the Metal shim renders into from its own thread.
///
/// The Metal shim owns the Direct3D device and makes the swap chain itself
/// (see Docs/renderer-architecture.md); the element only shows it, through
/// `setSwapChain`. `configure` and `nativeSwapChain` belong to an earlier
/// design, in which the platform made the swap chain, and go when their
/// last caller does.
@MainActor
public protocol PlatformSwapChainElement: PlatformElement {
    /// Shows a swap chain in the element, stretched to its frame: an
    /// `IDXGISwapChain1 *` made for composition, which the element retains.
    /// Nil shows nothing and lets go of the last one.
    func setSwapChain(_ swapChain: UnsafeMutableRawPointer?)
    /// Sets the size of the swap chain's buffers in pixels and their format
    /// (a `DXGI_FORMAT` value). Serialised against presentation.
    nonisolated func configure(pixelWidth: Int, pixelHeight: Int, dxgiFormat: UInt32) -> Bool
    /// The swap chain as an `IDXGISwapChain1 *` with a reference added for
    /// the caller, or nil before it is configured.
    nonisolated var nativeSwapChain: UnsafeMutableRawPointer? { get }
}

/// A scrolling viewport. Its single child is its content; the shim sets the
/// content's frame, whose size is the scrollable extent.
@MainActor
public protocol PlatformScrollElement: PlatformElement {
    /// The visible origin moved, by the user or by a call.
    var offsetChanged: (@MainActor (CGPoint) -> Void)? { get set }
    /// A user-driven scroll began (true) or ended (false).
    var interactionChanged: (@MainActor (Bool) -> Void)? { get set }
    func setAxes(horizontal: Bool, vertical: Bool)
    var showsIndicators: Bool { get set }
    var offset: CGPoint { get }
    /// Scrolls to an offset, limited to what the content allows. Calls
    /// `offsetChanged` when the offset moves, but not `interactionChanged`.
    func setOffset(_ offset: CGPoint, animated: Bool)
}

public enum ControlSize: Int32, Sendable { case regular, small, mini, large }

public enum ControlProminence: Int32, Sendable {
    case standard
    /// The accent-coloured default button.
    case prominent
    /// No background until hovered.
    case borderless
    case destructive
}

public struct ControlHandlers {
    /// A button was pressed, or a field's text was committed with Enter.
    public var activated: (@MainActor () -> Void)?
    /// A toggle, check box, slider, stepper, picker or segmented control
    /// changed: 0 or 1, the value, or the selected index.
    public var valueChanged: (@MainActor (Double) -> Void)?
    /// A field's text changed.
    public var textChanged: (@MainActor (String) -> Void)?
    /// A slider drag or a field edit began (true) or ended (false). A
    /// field's edit begins at the user's first change to its text, before
    /// `textChanged`. It ends when the field loses focus, or on Enter in a
    /// single-line field, where the end comes before `activated`.
    public var editingChanged: (@MainActor (Bool) -> Void)?
    public var colorChanged: (@MainActor (PlatformColor) -> Void)?
    /// A field received a key the shim may want first (Enter, Escape, Tab,
    /// arrows). Return true to consume it. Those keys go to `command`, then
    /// to the field's own editing, and only then to the element's `keyDown`
    /// handler and its ancestors'. Other keys skip `command`.
    public var command: (@MainActor (KeyEvent) -> Bool)?
    /// A field's selection moved. In UTF-16 units, as AppKit counts.
    public var selectionChanged: (@MainActor (NSRange) -> Void)?

    public init() {}
}

/// A stock control, drawn and operated by the platform.
@MainActor
public protocol PlatformControl: PlatformElement {
    var handlers: ControlHandlers { get set }
    var title: String { get set }
    /// Shown with or instead of the title.
    var image: (any PlatformImage)? { get set }
    var controlSize: ControlSize { get set }
    var prominence: ControlProminence { get set }
    /// 0 or 1 for toggles and check boxes; the value for sliders, steppers
    /// and determinate progress; the selected index for pickers and segmented controls.
    /// A value set here is kept as given, not limited to the range or the
    /// step, and calls no handler; a value the user sets is limited to both.
    var value: Double { get set }
    func setRange(minimum: Double, maximum: Double, step: Double)
    /// The items of a picker or segmented control.
    var items: [String] { get set }
    /// For progress: indeterminate, and a spinner instead of a bar.
    func setProgressStyle(isIndeterminate: Bool, isCircular: Bool)
    /// For a colour well.
    func setColor(_ color: PlatformColor, supportsAlpha: Bool)
    /// A menu that drops down from a button when it is pressed.
    var menu: (any PlatformMenu)? { get set }
    /// The size the control wants for a proposal, as its template measures.
    /// An infinite dimension means unconstrained.
    func measure(_ proposed: CGSize) -> CGSize
}

/// An editable text control: a field, a secure field or a multi-line editor.
@MainActor
public protocol PlatformField: PlatformControl {
    var text: String { get set }
    var placeholder: String { get set }
    func setFont(_ font: FontDescription, color: PlatformColor)
    var isEditable: Bool { get set }
    /// Draws no border or background, for fields the app styles itself.
    var isPlain: Bool { get set }
    var alignment: TextAlignment { get set }
    /// In UTF-16 units.
    var selection: NSRange { get set }
    /// Replaces the selected text as typing would. Where the platform's
    /// field keeps its own undo history, the insertion is recorded in it;
    /// the protocol itself has no undo.
    func insert(_ text: String)
    /// For an editor: the height its text needs at a width.
    func contentHeight(forWidth width: Double) -> Double
    func scrollSelectionToVisible()
}
