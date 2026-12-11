import CWSUBridge
import Foundation
import ShimSupport
import WSUPlatform

/// What an element must let go of, and in what order, once its Swift object
/// is gone. Kept outside the object, so that the deinit can hand it to the
/// main queue whole.
final class ElementLifetime: @unchecked Sendable {
    let handle: OpaquePointer
    /// The callback boxes, released last.
    var boxes: [AnyObject] = []
    /// Callback structs and menus set in the bridge, which go with the object.
    var clearsInput = false
    var clearsScroll = false
    var clearsControl = false
    var clearsDrop = false
    var clearsContextMenu = false
    var clearsButtonMenu = false
    /// Paths the element holds a reference to.
    var clip: CachedPath?
    var shape: CachedPath?

    init(handle: OpaquePointer) {
        self.handle = handle
    }

    /// Clears the callbacks in the bridge, releases the handle, then lets
    /// the boxes go. On the main queue, after the object's deinit.
    @MainActor
    func dispose() {
        HandleTable.forget(handle)
        if clearsInput { bridge.wsu_element_set_input_callbacks(handle, nil) }
        if clearsScroll { bridge.wsu_scroll_set_callbacks(handle, nil) }
        if clearsControl { bridge.wsu_control_set_callbacks(handle, nil) }
        if clearsDrop { bridge.wsu_element_set_drop_callbacks(handle, nil) }
        if clearsContextMenu { bridge.wsu_element_set_context_menu(handle, nil) }
        if clearsButtonMenu { bridge.wsu_button_set_menu(handle, nil) }
        if let clip { releaseAnyThreadHandle(clip.handle) }
        if let shape { releaseAnyThreadHandle(shape.handle) }
        clip = nil
        shape = nil
        bridge.wsu_release(UnsafeMutableRawPointer(handle))
        boxes.removeAll()
    }
}

/// An element of the bridge: a container, and the base of every other kind.
///
/// Every property the protocol can set reads back the last value set. The
/// bridge applies a value only when it changes.
@MainActor
public class BridgeElement: PlatformElement {
    /// The bridge's handle; the element owns one reference.
    public let handle: OpaquePointer
    public let kind: ElementKind
    let lifetime: ElementLifetime
    private lazy var inputBox: CallbackBox<BridgeElement> = makeBox()
    private lazy var dropBox: CallbackBox<BridgeElement> = makeBox()

    /// Takes over one reference to `handle`.
    init(handle: OpaquePointer, kind: ElementKind) {
        self.handle = handle
        self.kind = kind
        lifetime = ElementLifetime(handle: handle)
        HandleTable.register(self, for: handle)
    }

    nonisolated deinit {
        disposeOnMainQueue(lifetime) { $0.dispose() }
    }

    /// A box for one of the element's callback structs, kept until disposal.
    func makeBox() -> CallbackBox<BridgeElement> {
        let box = CallbackBox<BridgeElement>(self)
        lifetime.boxes.append(box)
        return box
    }

    // MARK: Making and finding elements

    /// A new element of the kind, owning the reference `wsu_element_create` returns.
    static func create(_ kind: ElementKind) -> OpaquePointer {
        guard let handle = bridge.wsu_element_create(Convert.elementKind(kind)) else {
            checkImplemented("wsu_element_create", "\(kind)")
            fatalError("WinSwiftUI: the bridge could not make a \(kind) element: \(bridgeLastError())")
        }
        return handle
    }

    /// The Swift object for an element handle, made for it if there is none.
    static func object(for handle: OpaquePointer) -> BridgeElement {
        if let element = HandleTable.object(for: handle) as? BridgeElement { return element }
        // A borrowed handle: the new object takes a reference of its own.
        bridge.wsu_retain(UnsafeMutableRawPointer(handle))
        let kind = Convert.elementKind(bridge.wsu_element_kind(handle))
        switch kind {
        case .container: return BridgeElement(handle: handle, kind: kind)
        case .text: return BridgeTextElement(handle: handle)
        case .shape: return BridgeShapeElement(handle: handle)
        case .image: return BridgeImageElement(handle: handle)
        case .canvas: return BridgeCanvasElement(handle: handle)
        case .swapChain: return BridgeSwapChainElement(handle: handle)
        case .scroll: return BridgeScrollElement(handle: handle)
        case .control(let control):
            return BridgePlatform.isFieldKind(control) ? BridgeField(handle: handle, controlKind: control)
                : BridgeControl(handle: handle, controlKind: control)
        }
    }

    static func cast(_ element: any PlatformElement, _ member: String) -> BridgeElement {
        guard let element = element as? BridgeElement else {
            preconditionFailure("WinSwiftUI: \(member): \(type(of: element)) is not an element of the bridge platform")
        }
        return element
    }

    // MARK: Tree

    public func insertChild(_ child: any PlatformElement, at index: Int?) {
        let child = Self.cast(child, "BridgeElement.insertChild")
        precondition(!(child is BridgeRootElement), "BridgeElement.insertChild: a window's root cannot become a child")
        bridge.wsu_element_insert_child(handle, child.handle, Int32(clamping: index ?? -1))
    }

    public func removeFromParent() {
        bridge.wsu_element_remove_from_parent(handle)
    }

    public var window: (any PlatformWindow)? {
        guard let window = bridge.wsu_element_window(handle) else { return nil }
        return HandleTable.object(for: window) as? BridgeWindow
    }

    // MARK: Geometry and appearance

    public var frame: CGRect = .zero {
        didSet { if frame != oldValue { bridge.wsu_element_set_frame(handle, WSURect(frame)) } }
    }

    public var transform: PlatformTransform = .identity {
        didSet { if transform != oldValue { bridge.wsu_element_set_transform(handle, WSUTransform(transform)) } }
    }

    public var opacity: Double = 1 {
        didSet { if opacity != oldValue { bridge.wsu_element_set_opacity(handle, opacity) } }
    }

    public var isHidden = false {
        didSet { if isHidden != oldValue { bridge.wsu_element_set_hidden(handle, isHidden) } }
    }

    public var clip: PlatformPath? {
        didSet {
            guard clip != oldValue else { return }
            if let clip {
                bridge.wsu_element_set_clip(handle, CachedPath.update(&lifetime.clip, to: clip))
            } else {
                bridge.wsu_element_set_clip(handle, nil)
                if let old = lifetime.clip { releaseAnyThreadHandle(old.handle) }
                lifetime.clip = nil
            }
        }
    }

    public var background: PlatformColor = .clear {
        didSet { if background != oldValue { bridge.wsu_element_set_background(handle, WSUColor(background)) } }
    }

    public var shadow: PlatformShadow? {
        didSet {
            guard shadow != oldValue else { return }
            if let shadow {
                var c = WSUShadow(color: WSUColor(shadow.color), radius: shadow.radius,
                                  offset: WSUPoint(x: Double(shadow.offset.width), y: Double(shadow.offset.height)))
                bridge.wsu_element_set_shadow(handle, &c)
            } else {
                bridge.wsu_element_set_shadow(handle, nil)
            }
        }
    }

    public func convertToWindow(_ point: CGPoint) -> CGPoint {
        CGPoint(bridge.wsu_element_convert_to_window(handle, WSUPoint(point)))
    }

    // MARK: Interaction

    public var isHitTestable = true {
        didSet { if isHitTestable != oldValue { bridge.wsu_element_set_hit_testable(handle, isHitTestable) } }
    }

    public var isEnabled = true {
        didSet { if isEnabled != oldValue { bridge.wsu_element_set_enabled(handle, isEnabled) } }
    }

    public var cursor: PlatformCursor = .arrow {
        didSet { if cursor != oldValue { bridge.wsu_element_set_cursor(handle, Convert.cursor(cursor)) } }
    }

    /// The image of the last `setCursorImage`, kept alive while it is the cursor.
    public private(set) var cursorImage: (any PlatformImage)?

    public func setCursorImage(_ image: (any PlatformImage)?, hotSpot: CGPoint) {
        let bridged = image.map { BridgePlatform.image($0, "BridgeElement.setCursorImage") }
        cursorImage = image
        bridge.wsu_element_set_cursor_image(handle, bridged?.handle, WSUPoint(hotSpot))
    }

    public var tooltip: String? {
        didSet {
            guard tooltip != oldValue else { return }
            if let tooltip {
                tooltip.withCString { bridge.wsu_element_set_tooltip(handle, $0) }
            } else {
                bridge.wsu_element_set_tooltip(handle, nil)
            }
        }
    }

    /// Which handlers are set, as the bridge was last told.
    private var inputMask: UInt32 = 0

    public var input = InputHandlers() {
        didSet { updateInputCallbacks() }
    }

    private func updateInputCallbacks() {
        let present: [Bool] = [
            input.pointerDown != nil, input.pointerUp != nil, input.pointerMoved != nil, input.pointerEntered != nil,
            input.pointerExited != nil, input.pointerCanceled != nil, input.scrolled != nil, input.magnified != nil,
            input.keyDown != nil, input.keyUp != nil, input.modifiersChanged != nil, input.focusChanged != nil,
            input.accessibilityActivated != nil, input.accessibilityAction != nil,
        ]
        var mask: UInt32 = 0
        for (bit, isSet) in present.enumerated() where isSet { mask |= 1 << UInt32(bit) }
        guard mask != inputMask else { return }
        inputMask = mask
        guard mask != 0 else {
            bridge.wsu_element_set_input_callbacks(handle, nil)
            return
        }
        // Only the handlers that are set: an element with none is
        // transparent to the pointer, here and in the headless platform.
        var c = WSUInputCallbacks()
        c.context = inputBox.context
        if present[0] { c.pointer_down = { context, event in InputDispatch.pointer(context, event, \.pointerDown) } }
        if present[1] { c.pointer_up = { context, event in InputDispatch.pointer(context, event, \.pointerUp) } }
        if present[2] { c.pointer_moved = { context, event in InputDispatch.pointer(context, event, \.pointerMoved) } }
        if present[3] { c.pointer_entered = { context, event in InputDispatch.crossing(context, event, \.pointerEntered) } }
        if present[4] { c.pointer_exited = { context, event in InputDispatch.crossing(context, event, \.pointerExited) } }
        if present[5] { c.pointer_canceled = { context in InputDispatch.plain(context, \.pointerCanceled) } }
        if present[6] { c.scrolled = { context, event in InputDispatch.scrolled(context, event) } }
        if present[7] { c.magnified = { context, event in InputDispatch.magnified(context, event) } }
        if present[8] { c.key_down = { context, event in InputDispatch.key(context, event, \.keyDown) } }
        if present[9] { c.key_up = { context, event in InputDispatch.key(context, event, \.keyUp) } }
        if present[10] { c.modifiers_changed = { context, modifiers in InputDispatch.modifiers(context, modifiers) } }
        if present[11] { c.focus_changed = { context, focused in InputDispatch.focus(context, focused) } }
        if present[12] { c.accessibility_activated = { context in InputDispatch.plain(context, \.accessibilityActivated) } }
        if present[13] { c.accessibility_action = { context, index in InputDispatch.action(context, index) } }
        lifetime.clearsInput = true
        bridge.wsu_element_set_input_callbacks(handle, &c)
    }

    public var tracksPointer = false {
        didSet { if tracksPointer != oldValue { bridge.wsu_element_set_tracks_pointer(handle, tracksPointer) } }
    }

    public func capturePointer() {
        bridge.wsu_element_capture_pointer(handle)
    }

    public func releasePointer() {
        bridge.wsu_element_release_pointer(handle)
    }

    public var isFocusable = false {
        didSet { if isFocusable != oldValue { bridge.wsu_element_set_focusable(handle, isFocusable) } }
    }

    @discardableResult
    public func focus() -> Bool {
        bridge.wsu_element_focus(handle)
    }

    public var contextMenu: (any PlatformMenu)? {
        didSet {
            guard contextMenu !== oldValue else { return }
            let menu = contextMenu.map { BridgePlatform.menu($0, "BridgeElement.contextMenu") }
            bridge.wsu_element_set_context_menu(handle, menu?.handle)
            checkImplemented("wsu_element_set_context_menu")
            lifetime.clearsContextMenu = contextMenu != nil
        }
    }

    public var accessibility = PlatformAccessibility() {
        didSet {
            guard accessibility != oldValue else { return }
            let arena = CallArena()
            withExtendedLifetime(arena) { bridge.wsu_element_set_accessibility(handle, arena.accessibility(accessibility)) }
        }
    }

    // MARK: Drag and drop

    public var dropHandlers: DropHandlers? {
        didSet {
            if dropHandlers == nil && oldValue == nil { return }
            if dropHandlers != nil {
                var c = WSUDropCallbacks()
                c.context = dropBox.context
                c.entered = { context, session, location, allowed in
                    DropDispatch.update(context, session, location, allowed, \.entered)
                }
                c.updated = { context, session, location, allowed in
                    DropDispatch.update(context, session, location, allowed, \.updated)
                }
                c.exited = { context, session in DropDispatch.exited(context, session) }
                c.dropped = { context, session, location, operation in
                    DropDispatch.dropped(context, session, location, operation)
                }
                c.ended = { context in DropDispatch.ended(context) }
                bridge.wsu_element_set_drop_callbacks(handle, &c)
                checkImplemented("wsu_element_set_drop_callbacks")
                lifetime.clearsDrop = true
            } else {
                bridge.wsu_element_set_drop_callbacks(handle, nil)
                checkImplemented("wsu_element_set_drop_callbacks")
            }
        }
    }

    private final class DragCompletion {
        let completion: @MainActor (DragOperations) -> Void
        /// The promises' context, which the bridge uses until the drag is over.
        let promises: UnsafeMutableRawPointer?
        init(_ completion: @escaping @MainActor (DragOperations) -> Void, promises: UnsafeMutableRawPointer?) {
            self.completion = completion
            self.promises = promises
        }
    }

    private final class DragPromises {
        let promises: [FilePromise]
        init(_ promises: [FilePromise]) { self.promises = promises }
    }

    public func beginDrag(items: [DataItem], promises: [FilePromise], preview: (any PlatformImage)?,
                          allowed: DragOperations, completion: @escaping @MainActor (DragOperations) -> Void) -> Bool {
        let previewImage = preview.map { BridgePlatform.image($0, "BridgeElement.beginDrag") }
        let promisesContext = promises.isEmpty ? nil : PendingCallbacks.register(DragPromises(promises))
        let context = PendingCallbacks.register(DragCompletion(completion, promises: promisesContext))
        let arena = CallArena()
        var promised = WSUFilePromises()
        promised.names = UnsafePointer(arena.strings(promises.map(\.name)))
        promised.count = Int32(promises.count)
        promised.context = promisesContext
        promised.write = { context, index, path, done, doneContext in
            BridgeElement.writePromise(context, index, path, done, doneContext)
        }
        let status = withExtendedLifetime(arena) {
            withUnsafePointer(to: &promised) { promised in
                bridge.wsu_drag_begin(handle, arena.dataItems(items), Int32(items.count), promises.isEmpty ? nil : promised,
                                      previewImage?.handle, allowed.rawValue, { context, operation in
                    guard let entry = PendingCallbacks.take(context, as: DragCompletion.self) else { return }
                    if let promises = entry.promises { PendingCallbacks.withdraw(promises) }
                    MainActor.assumeIsolated { entry.completion(DragOperations(rawValue: operation)) }
                }, context)
            }
        }
        checkImplemented("wsu_drag_begin")
        if status != 0 {
            // The drag did not start, so `completed` will not be called.
            PendingCallbacks.withdraw(context)
            if let promisesContext { PendingCallbacks.withdraw(promisesContext) }
            return false
        }
        return true
    }

    /// The bridge asks for a promise to be written at `path`, on the UI
    /// thread; `done` is called once, from whatever thread the writer
    /// completes on.
    private static func writePromise(_ context: UnsafeMutableRawPointer?, _ index: Int32, _ path: UnsafePointer<CChar>?,
                                     _ done: (@convention(c) (UnsafeMutableRawPointer?, Bool) -> Void)?,
                                     _ doneContext: UnsafeMutableRawPointer?) {
        guard let done else { return }
        guard let entry = PendingCallbacks.peek(context, as: DragPromises.self), let path,
              entry.promises.indices.contains(Int(index)) else {
            return done(doneContext, false)
        }
        let ticket = UInt(bitPattern: doneContext)
        let once = PromiseCompletion()
        let url = URL(fileURLWithPath: String(cString: path))
        MainActor.assumeIsolated {
            entry.promises[Int(index)].write(url) { error in
                guard once.first() else { return }
                done(UnsafeMutableRawPointer(bitPattern: ticket), error == nil)
            }
        }
    }

    // MARK: Verification

    private final class RenderRequest {
        let completion: @MainActor (PlatformBitmap?) -> Void
        init(_ completion: @escaping @MainActor (PlatformBitmap?) -> Void) { self.completion = completion }
    }

    /// Drawn by the bridge before it returns, from its own record of the
    /// elements; nil (with the bridge's message) for a scale that is not
    /// positive or an element with no area.
    public func renderImage(scale: Double) -> (any PlatformImage)? {
        guard let image = bridge.wsu_element_render_image(handle, scale) else { return nil }
        return BridgeImage(handle: image, isTemplate: false)
    }

    /// The bridge calls back once, usually on a later turn of the loop; the
    /// element stays alive in the bridge until it has.
    public func render(_ completion: @escaping @MainActor (PlatformBitmap?) -> Void) {
        let context = PendingCallbacks.register(RenderRequest(completion))
        bridge.wsu_element_render(handle, { context, pixels, width, height, bytesPerRow, scale in
            guard let request = PendingCallbacks.take(context, as: RenderRequest.self) else { return }
            let bitmap = pixels.map {
                PlatformBitmap(width: Int(width), height: Int(height), bytesPerRow: Int(bytesPerRow),
                               data: Data(bytes: $0, count: Int(bytesPerRow) * Int(height)), scale: scale)
            }
            MainActor.assumeIsolated { request.completion(bitmap) }
        }, context)
    }
}

// MARK: Input callbacks

/// The C side of `WSUInputCallbacks`: find the element through its box, and
/// answer "not handled" when it is gone or has no handler.
enum InputDispatch {
    static func element(_ context: UnsafeMutableRawPointer?) -> BridgeElement? {
        CallbackBox<BridgeElement>.owner(context)
    }

    static func pointer(_ context: UnsafeMutableRawPointer?, _ event: UnsafePointer<WSUPointerEvent>?,
                        _ handler: KeyPath<InputHandlers, (@MainActor (PointerEvent) -> Bool)?>) -> Bool {
        MainActor.assumeIsolated {
            guard let event, let element = element(context), let handle = element.input[keyPath: handler] else {
                return false
            }
            return handle(PointerEvent(event.pointee))
        }
    }

    static func crossing(_ context: UnsafeMutableRawPointer?, _ event: UnsafePointer<WSUPointerEvent>?,
                         _ handler: KeyPath<InputHandlers, (@MainActor (PointerEvent) -> Void)?>) {
        MainActor.assumeIsolated {
            guard let event, let element = element(context), let handle = element.input[keyPath: handler] else { return }
            handle(PointerEvent(event.pointee))
        }
    }

    static func plain(_ context: UnsafeMutableRawPointer?, _ handler: KeyPath<InputHandlers, (@MainActor () -> Void)?>) {
        MainActor.assumeIsolated {
            guard let element = element(context), let handle = element.input[keyPath: handler] else { return }
            handle()
        }
    }

    static func scrolled(_ context: UnsafeMutableRawPointer?, _ event: UnsafePointer<WSUScrollEvent>?) -> Bool {
        MainActor.assumeIsolated {
            guard let event, let element = element(context), let handle = element.input.scrolled else { return false }
            return handle(ScrollEvent(event.pointee))
        }
    }

    static func magnified(_ context: UnsafeMutableRawPointer?, _ event: UnsafePointer<WSUMagnifyEvent>?) -> Bool {
        MainActor.assumeIsolated {
            guard let event, let element = element(context), let handle = element.input.magnified else { return false }
            return handle(MagnifyEvent(event.pointee))
        }
    }

    static func key(_ context: UnsafeMutableRawPointer?, _ event: UnsafePointer<WSUKeyEvent>?,
                    _ handler: KeyPath<InputHandlers, (@MainActor (KeyEvent) -> Bool)?>) -> Bool {
        MainActor.assumeIsolated {
            guard let event, let element = element(context), let handle = element.input[keyPath: handler] else {
                return false
            }
            return handle(KeyEvent(event.pointee))
        }
    }

    static func modifiers(_ context: UnsafeMutableRawPointer?, _ modifiers: UInt32) {
        MainActor.assumeIsolated {
            guard let element = element(context), let handle = element.input.modifiersChanged else { return }
            handle(Modifiers(rawValue: modifiers))
        }
    }

    static func focus(_ context: UnsafeMutableRawPointer?, _ focused: Bool) {
        MainActor.assumeIsolated {
            guard let element = element(context), let handle = element.input.focusChanged else { return }
            handle(focused)
        }
    }

    static func action(_ context: UnsafeMutableRawPointer?, _ index: Int32) {
        MainActor.assumeIsolated {
            guard let element = element(context), let handle = element.input.accessibilityAction else { return }
            handle(Int(index))
        }
    }
}

/// A promise's writer may complete more than once; the bridge hears the first.
private final class PromiseCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false

    func first() -> Bool {
        lock.withLock {
            defer { completed = true }
            return !completed
        }
    }
}

// MARK: Drop callbacks

/// A drag over the app's elements: one object from the drag's first
/// callback to its end, as the platform's interface has it, so that a
/// destination knows a drag it has already seen. It holds the bridge's
/// session until then.
@MainActor
final class BridgeDragSession: PlatformDragSession {
    let handle: OpaquePointer
    private var session: OpaquePointer?

    init(_ session: OpaquePointer) {
        handle = session
        self.session = session
        bridge.wsu_retain(UnsafeMutableRawPointer(session))
    }

    /// The drag is over: the bridge's session is let go.
    func invalidate() {
        guard let session else { return }
        self.session = nil
        bridge.wsu_release(UnsafeMutableRawPointer(session))
    }

    private func live(_ member: String) -> OpaquePointer {
        guard let session else {
            preconditionFailure("WinSwiftUI: PlatformDragSession.\(member) was used after the drag ended; read the "
                + "data while it is over or dropped on the element")
        }
        return session
    }

    var types: [String] {
        let session = live("types")
        let count = bridge.wsu_drag_type_count(session)
        checkImplemented("wsu_drag_type_count")
        var result: [String] = []
        for index in 0..<max(0, count) {
            guard let type = bridge.wsu_drag_type(session, index) else { break }
            result.append(String(cString: type))
        }
        return result
    }

    private final class Receiver {
        var data: Data?
    }

    func data(forType type: String) -> Data? {
        let session = live("data(forType:)")
        let receiver = Receiver()
        let context = PendingCallbacks.register(receiver)
        defer { PendingCallbacks.withdraw(context) }
        let status = type.withCString { type in
            bridge.wsu_drag_read(session, type, { context, bytes, length in
                guard let receiver = PendingCallbacks.peek(context, as: Receiver.self), let bytes else { return }
                receiver.data = Data(bytes: bytes, count: length)
            }, context)
        }
        checkImplemented("wsu_drag_read")
        return status == 0 ? receiver.data : nil
    }
}

enum DropDispatch {
    static func element(_ context: UnsafeMutableRawPointer?) -> BridgeElement? {
        CallbackBox<BridgeElement>.owner(context)
    }

    /// The drag in progress. The bridge has one drag at a time; a callback
    /// with another session is a new drag.
    @MainActor private static var current: BridgeDragSession?

    /// Runs `body` with the drag's session object, the same through the drag.
    @MainActor
    static func withSession<R>(_ session: OpaquePointer?, _ body: (BridgeDragSession) -> R) -> R {
        if let current, current.handle == session { return body(current) }
        current?.invalidate()
        current = nil
        guard let session else { preconditionFailure("WinSwiftUI: the bridge gave a drop callback no drag session") }
        let wrapper = BridgeDragSession(session)
        current = wrapper
        return body(wrapper)
    }

    static func update(_ context: UnsafeMutableRawPointer?, _ session: OpaquePointer?, _ location: WSUPoint,
                       _ allowed: UInt32,
                       _ handler: KeyPath<DropHandlers,
                                          (@MainActor (any PlatformDragSession, CGPoint, DragOperations) -> DragOperations)?>)
        -> UInt32 {
        MainActor.assumeIsolated {
            guard let element = element(context), let handle = element.dropHandlers?[keyPath: handler] else { return 0 }
            return withSession(session) {
                handle($0, CGPoint(location), DragOperations(rawValue: allowed)).rawValue
            }
        }
    }

    static func exited(_ context: UnsafeMutableRawPointer?, _ session: OpaquePointer?) {
        MainActor.assumeIsolated {
            guard let element = element(context), let handle = element.dropHandlers?.exited else { return }
            withSession(session) { handle($0) }
        }
    }

    static func dropped(_ context: UnsafeMutableRawPointer?, _ session: OpaquePointer?, _ location: WSUPoint,
                        _ operation: UInt32) -> Bool {
        MainActor.assumeIsolated {
            guard let element = element(context), let handle = element.dropHandlers?.dropped else { return false }
            return withSession(session) { handle($0, CGPoint(location), DragOperations(rawValue: operation)) }
        }
    }

    /// Every element the drag entered hears this; the drag's session ends
    /// once the first has.
    static func ended(_ context: UnsafeMutableRawPointer?) {
        MainActor.assumeIsolated {
            defer {
                current?.invalidate()
                current = nil
            }
            guard let element = element(context), let handle = element.dropHandlers?.ended else { return }
            handle()
        }
    }
}

// MARK: The window's root

/// The element that fills a window's content area. Its frame is the content
/// area's and cannot be set to anything else.
@MainActor
final class BridgeRootElement: BridgeElement {
    unowned let owner: BridgeWindow

    init(handle: OpaquePointer, window: BridgeWindow) {
        owner = window
        super.init(handle: handle, kind: .container)
    }

    override var frame: CGRect {
        get { CGRect(origin: .zero, size: owner.contentSize) }
        set {
            // The header: "It always fills the content area:
            // wsu_element_set_frame on it fails."
            precondition(newValue == frame, "WinSwiftUI: a window's root element always fills the content area; "
                + "set the window's contentSize instead of the root's frame")
        }
    }
}

// MARK: Text

@MainActor
public final class BridgeTextElement: BridgeElement, PlatformTextElement {
    init(handle: OpaquePointer) {
        super.init(handle: handle, kind: .text)
    }

    public func setText(_ runs: [TextRun], options: TextLayoutOptions) {
        let arena = CallArena()
        let text = BridgeText(runs, arena: arena)
        withExtendedLifetime(arena) {
            bridge.wsu_text_set(handle, text.text, text.runs, text.count, arena.layoutOptions(options))
        }
    }

    public var isSelectable = false {
        didSet { if isSelectable != oldValue { bridge.wsu_text_set_selectable(handle, isSelectable) } }
    }
}

// MARK: Shape

@MainActor
public final class BridgeShapeElement: BridgeElement, PlatformShapeElement {
    init(handle: OpaquePointer) {
        super.init(handle: handle, kind: .shape)
    }

    public func setShape(_ path: PlatformPath, fill: Paint?, usesEvenOddFill: Bool, stroke: Paint?,
                         strokeStyle: StrokeStyle) {
        let pathHandle = CachedPath.update(&lifetime.shape, to: path)
        let arena = CallArena()
        withExtendedLifetime(arena) {
            bridge.wsu_shape_set(handle, pathHandle, arena.paint(fill), usesEvenOddFill, arena.paint(stroke),
                                 arena.strokeStyle(strokeStyle))
        }
    }
}

// MARK: Image

@MainActor
public final class BridgeImageElement: BridgeElement, PlatformImageElement {
    init(handle: OpaquePointer) {
        super.init(handle: handle, kind: .image)
    }

    public func setImage(_ image: (any PlatformImage)?, interpolation: ImageInterpolation, tint: PlatformColor?) {
        let bridged = image.map { BridgePlatform.image($0, "BridgeImageElement.setImage") }
        bridge.wsu_image_set(handle, bridged?.handle, Convert.interpolation(interpolation), WSUColor(tint ?? .clear))
    }
}

// MARK: Canvas

@MainActor
public final class BridgeCanvasElement: BridgeElement, PlatformCanvasElement {
    init(handle: OpaquePointer) {
        super.init(handle: handle, kind: .canvas)
    }

    public func draw(_ commands: [DrawCommand], size: CGSize) {
        bridge.wsu_canvas_begin(handle, WSUSize(size))
        checkImplemented("wsu_canvas_begin")
        for command in commands {
            let arena = CallArena()
            withExtendedLifetime(arena) {
                switch command {
                case .saveState:
                    bridge.wsu_canvas_save(handle)
                    checkImplemented("wsu_canvas_save")
                case .restoreState:
                    bridge.wsu_canvas_restore(handle)
                    checkImplemented("wsu_canvas_restore")
                case .concatenate(let transform):
                    bridge.wsu_canvas_concat_transform(handle, WSUTransform(transform))
                    checkImplemented("wsu_canvas_concat_transform")
                case .clip(let path, let evenOdd):
                    bridge.wsu_canvas_clip(handle, PathCache.path(path), evenOdd)
                    checkImplemented("wsu_canvas_clip")
                case .setOpacity(let opacity):
                    bridge.wsu_canvas_set_opacity(handle, opacity)
                    checkImplemented("wsu_canvas_set_opacity")
                case .fill(let path, let paint, let evenOdd):
                    bridge.wsu_canvas_fill(handle, PathCache.path(path), arena.paint(paint), evenOdd)
                    checkImplemented("wsu_canvas_fill")
                case .stroke(let path, let paint, let style):
                    bridge.wsu_canvas_stroke(handle, PathCache.path(path), arena.paint(paint), arena.strokeStyle(style))
                    checkImplemented("wsu_canvas_stroke")
                case .image(let image, let rect, let interpolation, let tint):
                    let bridged = BridgePlatform.image(image, "BridgeCanvasElement.draw")
                    bridge.wsu_canvas_draw_image(handle, bridged.handle, WSURect(rect), Convert.interpolation(interpolation),
                                                 WSUColor(tint ?? .clear))
                    checkImplemented("wsu_canvas_draw_image")
                case .text(let runs, let options, let rect):
                    let text = BridgeText(runs, arena: arena)
                    bridge.wsu_canvas_draw_text(handle, text.text, text.runs, text.count, arena.layoutOptions(options),
                                                WSURect(rect))
                    checkImplemented("wsu_canvas_draw_text")
                }
            }
        }
        bridge.wsu_canvas_end(handle)
        checkImplemented("wsu_canvas_end")
    }

    public func snapshot(scale: Double) -> (any PlatformImage)? {
        guard let image = bridge.wsu_canvas_snapshot(handle, scale) else {
            checkImplemented("wsu_canvas_snapshot")
            return nil
        }
        return BridgeImage(handle: image, isTemplate: false)
    }
}

// MARK: Swap chain

@MainActor
public final class BridgeSwapChainElement: BridgeElement, PlatformSwapChainElement {
    init(handle: OpaquePointer) {
        super.init(handle: handle, kind: .swapChain)
    }

    /// The element takes a reference of its own to the swap chain.
    public func setSwapChain(_ swapChain: UnsafeMutableRawPointer?) {
        let status = bridge.wsu_swap_chain_set(handle, swapChain)
        checkImplemented("wsu_swap_chain_set")
        precondition(status == 0, "WinSwiftUI: the bridge could not show the swap chain: \(bridgeLastError())")
    }

    /// Superseded by `setSwapChain`: the Metal shim makes the swap chain.
    public nonisolated func configure(pixelWidth: Int, pixelHeight: Int, dxgiFormat: UInt32) -> Bool {
        unimplemented()
    }

    /// Superseded by `setSwapChain`: the platform makes no swap chain.
    public nonisolated var nativeSwapChain: UnsafeMutableRawPointer? { nil }
}

// MARK: Scroll

@MainActor
public final class BridgeScrollElement: BridgeElement, PlatformScrollElement {
    public var offsetChanged: (@MainActor (CGPoint) -> Void)?
    public var interactionChanged: (@MainActor (Bool) -> Void)?
    /// The offset as the bridge last reported it.
    private var lastOffset: CGPoint = .zero

    init(handle: OpaquePointer) {
        super.init(handle: handle, kind: .scroll)
        let box = makeBox()
        var c = WSUScrollCallbacks()
        c.context = box.context
        c.offset_changed = { context, offset in
            MainActor.assumeIsolated {
                guard let element = CallbackBox<BridgeElement>.owner(context) as? BridgeScrollElement else { return }
                element.lastOffset = CGPoint(offset)
                element.offsetChanged?(CGPoint(offset))
            }
        }
        c.interaction_changed = { context, scrolling in
            MainActor.assumeIsolated {
                guard let element = CallbackBox<BridgeElement>.owner(context) as? BridgeScrollElement else { return }
                element.interactionChanged?(scrolling)
            }
        }
        bridge.wsu_scroll_set_callbacks(handle, &c)
        checkImplemented("wsu_scroll_set_callbacks")
        lifetime.clearsScroll = true
    }

    public func setAxes(horizontal: Bool, vertical: Bool) {
        bridge.wsu_scroll_set_axes(handle, horizontal, vertical)
        checkImplemented("wsu_scroll_set_axes")
    }

    /// Both indicators: setting it sets both, and it reads true while
    /// either is shown.
    public var showsIndicators: Bool {
        get { showsHorizontalIndicator || showsVerticalIndicator }
        set {
            guard newValue != showsHorizontalIndicator || newValue != showsVerticalIndicator else { return }
            storedHorizontalIndicator = newValue
            storedVerticalIndicator = newValue
            bridge.wsu_scroll_set_indicators_visible(handle, newValue)
            checkImplemented("wsu_scroll_set_indicators_visible")
        }
    }

    private var storedHorizontalIndicator = true
    private var storedVerticalIndicator = true

    public var showsHorizontalIndicator: Bool {
        get { storedHorizontalIndicator }
        set { setIndicators(horizontal: newValue, vertical: storedVerticalIndicator) }
    }

    public var showsVerticalIndicator: Bool {
        get { storedVerticalIndicator }
        set { setIndicators(horizontal: storedHorizontalIndicator, vertical: newValue) }
    }

    private func setIndicators(horizontal: Bool, vertical: Bool) {
        guard horizontal != storedHorizontalIndicator || vertical != storedVerticalIndicator else { return }
        storedHorizontalIndicator = horizontal
        storedVerticalIndicator = vertical
        bridge.wsu_scroll_set_indicators(handle, horizontal, vertical)
    }

    /// Read from the bridge, which is authoritative.
    public var offset: CGPoint {
        let offset = bridge.wsu_scroll_offset(handle)
        checkImplemented("wsu_scroll_offset")
        lastOffset = CGPoint(offset)
        return lastOffset
    }

    public func setOffset(_ offset: CGPoint, animated: Bool) {
        bridge.wsu_scroll_set_offset(handle, WSUPoint(offset), animated)
        checkImplemented("wsu_scroll_set_offset")
    }
}
