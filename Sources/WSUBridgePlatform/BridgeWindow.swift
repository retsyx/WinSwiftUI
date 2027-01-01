import CWSUBridge
import Foundation
import WSUPlatform

final class WindowLifetime: @unchecked Sendable {
    let handle: OpaquePointer
    var boxes: [AnyObject] = []
    var clearsKeyPreview = false

    init(handle: OpaquePointer) {
        self.handle = handle
    }

    /// The platform holds an open window, so a window's object goes only
    /// after the window has closed. Its callbacks are removed
    /// (`wsu_window_set_callbacks`), which also drops any the bridge had
    /// queued, so the boxes go at once.
    @MainActor
    func dispose() {
        HandleTable.forget(handle)
        if clearsKeyPreview { bridge.wsu_window_set_key_preview(handle, nil, nil) }
        bridge.wsu_window_set_callbacks(handle, nil)
        bridge.wsu_release(UnsafeMutableRawPointer(handle))
        boxes.removeAll()
    }
}

/// A window of the bridge. The platform holds it from creation until it
/// closes, as the bridge holds an open window.
///
/// Geometry is read from the bridge, which is authoritative; once the window
/// has closed, the last values read are returned. The other properties read
/// back the last value set.
@MainActor
public final class BridgeWindow: PlatformWindow {
    public let handle: OpaquePointer
    let lifetime: WindowLifetime
    unowned let platform: BridgePlatform
    public weak var delegate: (any PlatformWindowDelegate)?
    private(set) var rootElement: BridgeRootElement!
    public var root: any PlatformElement { rootElement }
    public private(set) var isClosed = false

    private var lastFrame: CGRect = .zero
    private var lastContentSize: CGSize = .zero
    private var lastScale: Double = 1
    private var lastTitleBarHeight: Double = 0
    private var lastContentInsets = PlatformInsets.zero

    /// `title` is what the bridge shows in a new window: the app's name.
    init(platform: BridgePlatform, style: WindowStyle, title: String) {
        let box = CallbackBox<BridgeWindow>()
        var c = WSUWindowCallbacks()
        c.context = box.context
        c.should_close = { context in
            MainActor.assumeIsolated {
                guard let window = CallbackBox<BridgeWindow>.owner(context) else { return true }
                return window.delegate?.windowShouldClose(window) ?? true
            }
        }
        c.closed = { context in
            MainActor.assumeIsolated { CallbackBox<BridgeWindow>.owner(context)?.didClose() }
        }
        c.activation_changed = { context, active in
            WindowDispatch.notify(context) { $0.delegate?.window($0, didChangeActivation: active) }
        }
        c.resized = { context, size in
            WindowDispatch.notify(context) { window in
                window.lastContentSize = CGSize(size)
                window.delegate?.window(window, didResizeContentTo: CGSize(size))
            }
        }
        c.moved = { context, origin in
            WindowDispatch.notify(context) { window in
                window.lastFrame.origin = CGPoint(origin)
                window.delegate?.window(window, didMoveTo: CGPoint(origin))
            }
        }
        c.scale_changed = { context, scale in
            WindowDispatch.notify(context) { window in
                window.lastScale = scale
                window.delegate?.window(window, didChangeScaleTo: scale)
            }
        }
        c.minimized_changed = { context, minimized in
            WindowDispatch.notify(context) { $0.delegate?.window($0, didChangeMinimized: minimized) }
        }
        c.occlusion_changed = { context, visible in
            WindowDispatch.notify(context) { $0.delegate?.window($0, didChangeOcclusion: visible) }
        }
        c.live_resize_changed = { context, resizing in
            WindowDispatch.notify(context) { $0.delegate?.window($0, didChangeLiveResize: resizing) }
        }
        c.full_screen_changed = { context, fullScreen in
            WindowDispatch.notify(context) { $0.delegate?.window($0, didChangeFullScreen: fullScreen) }
        }
        guard let handle = bridge.wsu_window_create(style.rawValue, &c) else {
            fatalError("WinSwiftUI: the bridge could not make a window: \(bridgeLastError())")
        }
        self.handle = handle
        self.platform = platform
        self.style = style
        self.title = title
        lifetime = WindowLifetime(handle: handle)
        lifetime.boxes.append(box)
        box.owner = self
        HandleTable.register(self, for: handle)
        guard let root = bridge.wsu_window_root(handle) else {
            fatalError("WinSwiftUI: the bridge's window has no root element: \(bridgeLastError())")
        }
        // Borrowed: the root's object takes a reference of its own.
        bridge.wsu_retain(UnsafeMutableRawPointer(root))
        rootElement = BridgeRootElement(handle: root, window: self)
    }

    nonisolated deinit {
        disposeOnMainQueue(lifetime) { $0.dispose() }
    }

    private func didClose() {
        guard !isClosed else { return }
        isClosed = true
        sheets.removeAll()
        delegate?.windowDidClose(self)
        platform.windowDidClose(self)
    }

    // MARK: Geometry

    public var title: String {
        didSet {
            guard title != oldValue else { return }
            title.withCString { bridge.wsu_window_set_title(handle, $0) }
        }
    }

    public var style: WindowStyle {
        didSet { if style != oldValue { bridge.wsu_window_set_style(handle, style.rawValue) } }
    }

    /// As set; `.system`, following the application's theme, by default.
    public var theme: PlatformTheme = .system {
        didSet { if theme != oldValue { bridge.wsu_window_set_theme(handle, Convert.theme(theme)) } }
    }

    public var frame: CGRect {
        get {
            if !isClosed { lastFrame = CGRect(bridge.wsu_window_frame(handle)) }
            return lastFrame
        }
        set { bridge.wsu_window_set_frame(handle, WSURect(newValue.standardized)) }
    }

    public var contentSize: CGSize {
        get {
            if !isClosed { lastContentSize = CGSize(bridge.wsu_window_content_size(handle)) }
            return lastContentSize
        }
        set { bridge.wsu_window_set_content_size(handle, WSUSize(newValue)) }
    }

    public var minimumContentSize: CGSize = .zero {
        didSet {
            if minimumContentSize != oldValue { bridge.wsu_window_set_min_content_size(handle, WSUSize(minimumContentSize)) }
        }
    }

    /// Infinite on both axes, no limit, by default.
    public var maximumContentSize = CGSize(width: CGFloat.infinity, height: .infinity) {
        didSet {
            if maximumContentSize != oldValue {
                bridge.wsu_window_set_max_content_size(handle, WSUSize(maximumContentSize))
            }
        }
    }

    public var titleBarHeight: Double {
        if !isClosed { lastTitleBarHeight = bridge.wsu_window_title_bar_height(handle) }
        return lastTitleBarHeight
    }

    public var contentInsets: PlatformInsets {
        if !isClosed { lastContentInsets = PlatformInsets(bridge.wsu_window_content_insets(handle)) }
        return lastContentInsets
    }

    public var scale: Double {
        if !isClosed { lastScale = bridge.wsu_window_scale(handle) }
        return lastScale
    }

    // MARK: State

    public func show(activating: Bool) {
        precondition(!isClosed, "BridgeWindow.show: the window \"\(title)\" is closed")
        bridge.wsu_window_show(handle, activating)
    }

    public func hide() {
        bridge.wsu_window_hide(handle)
    }

    public func close() {
        bridge.wsu_window_close(handle)
    }

    public func minimize() {
        bridge.wsu_window_minimize(handle)
    }

    public func restore() {
        bridge.wsu_window_restore(handle)
    }

    public func toggleMaximize() {
        bridge.wsu_window_toggle_maximize(handle)
    }

    public var isVisible: Bool { bridge.wsu_window_is_visible(handle) }
    public var isActive: Bool { bridge.wsu_window_is_active(handle) }
    public var isMinimized: Bool { bridge.wsu_window_is_minimized(handle) }
    public var isMaximized: Bool { bridge.wsu_window_is_maximized(handle) }

    /// The bridge's own state (`wsu_window_is_full_screen`), which is the
    /// new one during the moves and resizes a change reports. A closed
    /// window is not in full screen.
    public var isFullScreen: Bool { bridge.wsu_window_is_full_screen(handle) }

    public func setFullScreen(_ fullScreen: Bool) {
        guard !isClosed else { return }
        bridge.wsu_window_set_full_screen(handle, fullScreen)
    }

    private weak var ownerWindow: BridgeWindow?

    public var owner: (any PlatformWindow)? {
        get { ownerWindow }
        set {
            let window = newValue.map { BridgePlatform.window($0, "BridgeWindow.owner") }
            ownerWindow = window
            bridge.wsu_window_set_owner(handle, window?.handle)
        }
    }

    public func requestAttention(_ attention: PlatformAttention?) {
        let asked: WSUAttention
        switch attention {
        case nil: asked = WSUAttentionNone
        case .informational?: asked = WSUAttentionInformational
        case .critical?: asked = WSUAttentionCritical
        }
        bridge.wsu_window_request_attention(handle, asked)
    }

    public var isAlwaysOnTop = false {
        didSet { if isAlwaysOnTop != oldValue { bridge.wsu_window_set_always_on_top(handle, isAlwaysOnTop) } }
    }

    public var opacity: Double = 1 {
        didSet { if opacity != oldValue { bridge.wsu_window_set_opacity(handle, opacity) } }
    }

    public var isOpaque = true {
        didSet { if isOpaque != oldValue { bridge.wsu_window_set_opaque(handle, isOpaque) } }
    }

    public var pointerPassThrough: PointerPassThrough = .none {
        didSet {
            guard pointerPassThrough != oldValue else { return }
            bridge.wsu_window_set_pointer_pass_through(handle, Convert.passThrough(pointerPassThrough))
        }
    }

    /// False once the window has closed.
    public func takesPointer(at point: CGPoint) -> Bool {
        !isClosed && bridge.wsu_window_takes_pointer_at(handle, WSUPoint(point))
    }

    public var activatesOnClick = true {
        didSet { if activatesOnClick != oldValue { bridge.wsu_window_set_activates_on_click(handle, activatesOnClick) } }
    }

    public var menuBar: (any PlatformMenu)? {
        didSet {
            guard menuBar !== oldValue else { return }
            let menu = menuBar.map { BridgePlatform.menu($0, "BridgeWindow.menuBar") }
            bridge.wsu_window_set_menu_bar(handle, menu?.handle)
            checkImplemented("wsu_window_set_menu_bar")
        }
    }

    public var dragRegions: [CGRect] = [] {
        didSet {
            guard dragRegions != oldValue else { return }
            let rects = dragRegions.map { WSURect($0) }
            rects.withUnsafeBufferPointer { bridge.wsu_window_set_drag_region(handle, $0.baseAddress, Int32($0.count)) }
        }
    }

    public var isDocumentEdited = false {
        didSet { if isDocumentEdited != oldValue { bridge.wsu_window_set_document_edited(handle, isDocumentEdited) } }
    }

    public func beginDrag() {
        bridge.wsu_window_begin_drag(handle)
    }

    // MARK: Keyboard

    public var focusedElement: (any PlatformElement)? {
        bridge.wsu_window_focused_element(handle).map { BridgeElement.object(for: $0) }
    }

    public func clearFocus() {
        bridge.wsu_window_clear_focus(handle)
    }

    /// The handle is borrowed: an element the Swift side already has is that
    /// same object, and one it has not seen gets an object of its own, which
    /// takes a reference (`BridgeElement.object(for:)`). The window's root is
    /// its root object.
    public func element(at point: CGPoint) -> (any PlatformElement)? {
        guard !isClosed, let element = bridge.wsu_window_element_at(handle, WSUPoint(point)) else { return nil }
        return BridgeElement.object(for: element)
    }

    private lazy var keyPreviewBox: CallbackBox<BridgeWindow> = {
        let box = CallbackBox<BridgeWindow>(self)
        lifetime.boxes.append(box)
        return box
    }()

    public var keyPreview: (@MainActor (KeyEvent, _ isDown: Bool) -> Bool)? {
        didSet {
            if keyPreview != nil && !lifetime.clearsKeyPreview {
                lifetime.clearsKeyPreview = true
                bridge.wsu_window_set_key_preview(handle, { context, event, down in
                    guard let event else { return false }
                    let key = KeyEvent(event.pointee)
                    return MainActor.assumeIsolated {
                        guard let window = CallbackBox<BridgeWindow>.owner(context), let preview = window.keyPreview else {
                            return false
                        }
                        return preview(key, down)
                    }
                }, keyPreviewBox.context)
            } else if keyPreview == nil && lifetime.clearsKeyPreview {
                lifetime.clearsKeyPreview = false
                bridge.wsu_window_set_key_preview(handle, nil, nil)
            }
        }
    }

    // MARK: Sheets

    /// Sheets shown on the window, held until dismissed.
    private var sheets: [BridgeElement] = []

    public func showSheet(_ content: any PlatformElement, size: CGSize) -> Bool {
        let element = BridgeElement.cast(content, "BridgeWindow.showSheet")
        let status = bridge.wsu_sheet_show(handle, element.handle, WSUSize(size))
        checkImplemented("wsu_sheet_show")
        guard status == 0 else { return false }
        sheets.append(element)
        return true
    }

    public func dismissSheet(_ content: any PlatformElement) {
        let element = BridgeElement.cast(content, "BridgeWindow.dismissSheet")
        bridge.wsu_sheet_dismiss(element.handle)
        checkImplemented("wsu_sheet_dismiss")
        sheets.removeAll { $0 === element }
    }

    /// It stays at the top of the content area, centred across it. Nothing
    /// happens when the content is not this window's sheet.
    public func setSheetSize(_ size: CGSize, for content: any PlatformElement) {
        let element = BridgeElement.cast(content, "BridgeWindow.setSheetSize")
        guard sheets.contains(where: { $0 === element }) else { return }
        bridge.wsu_sheet_set_content_size(element.handle, WSUSize(size))
    }
}

/// The C side of `WSUWindowCallbacks`.
enum WindowDispatch {
    static func notify(_ context: UnsafeMutableRawPointer?, _ body: @MainActor (BridgeWindow) -> Void) {
        MainActor.assumeIsolated {
            guard let window = CallbackBox<BridgeWindow>.owner(context) else { return }
            body(window)
        }
    }
}
