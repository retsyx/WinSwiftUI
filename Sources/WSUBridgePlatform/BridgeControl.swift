import CWSUBridge
import Foundation
import WSUPlatform

/// A stock control. Its control callbacks are set when it is made, and
/// report only the user's actions; the values they report are what the
/// read-back properties return until the next change.
@MainActor
public class BridgeControl: BridgeElement, PlatformControl {
    public let controlKind: ControlKind
    public var handlers = ControlHandlers()

    init(handle: OpaquePointer, controlKind: ControlKind) {
        self.controlKind = controlKind
        super.init(handle: handle, kind: .control(controlKind))
        let box = makeBox()
        var c = WSUControlCallbacks()
        c.context = box.context
        c.activated = { context in
            ControlDispatch.run(context) { $0.handlers.activated?() }
        }
        c.value_changed = { context, value in
            ControlDispatch.run(context) { $0.handlers.valueChanged?(value) }
        }
        c.text_changed = { context, text in
            let string = text.map { String(cString: $0) } ?? ""
            ControlDispatch.run(context) { control in
                (control as? BridgeField)?.lastText = string
                control.handlers.textChanged?(string)
            }
        }
        c.editing_changed = { context, editing in
            ControlDispatch.run(context) { $0.handlers.editingChanged?(editing) }
        }
        c.color_changed = { context, color in
            ControlDispatch.run(context) { $0.handlers.colorChanged?(PlatformColor(color)) }
        }
        c.command = { context, event in
            guard let event else { return false }
            let key = KeyEvent(event.pointee)
            return ControlDispatch.answer(context) { $0.handlers.command?(key) ?? false }
        }
        c.selection_changed = { context, location, length in
            ControlDispatch.run(context) {
                $0.handlers.selectionChanged?(NSRange(location: Int(location), length: Int(length)))
            }
        }
        bridge.wsu_control_set_callbacks(handle, &c)
        checkImplemented("wsu_control_set_callbacks")
        lifetime.clearsControl = true
        // As in the headless platform: every control but a progress
        // indicator takes keyboard focus.
        isFocusable = controlKind != .progress
    }

    public var title = "" {
        didSet {
            guard title != oldValue else { return }
            title.withCString { bridge.wsu_control_set_title(handle, $0) }
            checkImplemented("wsu_control_set_title")
        }
    }

    public var image: (any PlatformImage)? {
        didSet {
            guard image !== oldValue else { return }
            let bridged = image.map { BridgePlatform.image($0, "BridgeControl.image") }
            bridge.wsu_control_set_image(handle, bridged?.handle)
            checkImplemented("wsu_control_set_image")
        }
    }

    public var controlSize: ControlSize = .regular {
        didSet {
            guard controlSize != oldValue else { return }
            bridge.wsu_control_set_size(handle, Convert.controlSize(controlSize))
            checkImplemented("wsu_control_set_size")
        }
    }

    public var prominence: ControlProminence = .standard {
        didSet {
            guard prominence != oldValue else { return }
            bridge.wsu_control_set_prominence(handle, Convert.prominence(prominence))
            checkImplemented("wsu_control_set_prominence")
        }
    }

    /// Read from the bridge, which keeps a value set here as given and
    /// reports the user's changes.
    public var value: Double {
        get {
            let value = bridge.wsu_control_value(handle)
            checkImplemented("wsu_control_value")
            return value
        }
        set {
            bridge.wsu_control_set_value(handle, newValue)
            checkImplemented("wsu_control_set_value")
        }
    }

    public func setRange(minimum: Double, maximum: Double, step: Double) {
        bridge.wsu_control_set_range(handle, minimum, maximum, step)
        checkImplemented("wsu_control_set_range")
    }

    /// Setting them enables every item, here as in the bridge, also when
    /// they are the items the control has.
    public var items: [String] = [] {
        didSet {
            storedDisabledItems = []
            let arena = CallArena()
            withExtendedLifetime(arena) {
                bridge.wsu_control_set_items(handle, arena.strings(items), Int32(items.count))
            }
            checkImplemented("wsu_control_set_items")
        }
    }

    private var storedDisabledItems = IndexSet()

    /// One flag per item to the bridge; indexes past the items are kept and
    /// apply to none.
    public var disabledItems: IndexSet {
        get { storedDisabledItems }
        set {
            guard newValue != storedDisabledItems else { return }
            storedDisabledItems = newValue
            let flags = items.indices.map { !newValue.contains($0) }
            flags.withUnsafeBufferPointer {
                bridge.wsu_control_set_items_enabled(handle, $0.baseAddress, Int32($0.count))
            }
        }
    }

    public func setProgressStyle(isIndeterminate: Bool, isCircular: Bool) {
        bridge.wsu_progress_set_style(handle, isIndeterminate, isCircular)
        checkImplemented("wsu_progress_set_style")
    }

    public func setColor(_ color: PlatformColor, supportsAlpha: Bool) {
        bridge.wsu_color_well_set(handle, WSUColor(color), supportsAlpha)
        checkImplemented("wsu_color_well_set")
    }

    public var menu: (any PlatformMenu)? {
        didSet {
            guard menu !== oldValue else { return }
            let bridged = menu.map { BridgePlatform.menu($0, "BridgeControl.menu") }
            bridge.wsu_button_set_menu(handle, bridged?.handle)
            checkImplemented("wsu_button_set_menu")
            lifetime.clearsButtonMenu = menu != nil
        }
    }

    public func measure(_ proposed: CGSize) -> CGSize {
        let size = bridge.wsu_control_measure(handle, WSUSize(proposed))
        checkImplemented("wsu_control_measure")
        return CGSize(size)
    }

    /// Read from the bridge, which measures them from the template.
    public var contentInsets: PlatformInsets {
        PlatformInsets(bridge.wsu_control_content_insets(handle))
    }
}

/// A text field, secure field or text editor.
@MainActor
public final class BridgeField: BridgeControl, PlatformField {
    /// The text as the user's last change reported it.
    var lastText = ""

    override init(handle: OpaquePointer, controlKind: ControlKind) {
        super.init(handle: handle, controlKind: controlKind)
        storedWrapsLines = controlKind == .textEditor
    }

    private final class TextReceiver {
        var text: String?
    }

    /// Read from the bridge, since a programmatic `insert` changes it
    /// without a callback.
    public var text: String {
        get {
            let receiver = TextReceiver()
            let context = PendingCallbacks.register(receiver)
            defer { PendingCallbacks.withdraw(context) }
            bridge.wsu_field_read_text(handle, { context, text in
                guard let receiver = PendingCallbacks.peek(context, as: TextReceiver.self) else { return }
                receiver.text = text.map { String(cString: $0) } ?? ""
            }, context)
            checkImplemented("wsu_field_read_text")
            if let text = receiver.text { lastText = text }
            return lastText
        }
        set {
            newValue.withCString { bridge.wsu_field_set_text(handle, $0) }
            checkImplemented("wsu_field_set_text")
            lastText = newValue
        }
    }

    public var placeholder = "" {
        didSet {
            guard placeholder != oldValue else { return }
            placeholder.withCString { bridge.wsu_field_set_placeholder(handle, $0) }
            checkImplemented("wsu_field_set_placeholder")
        }
    }

    public func setFont(_ font: FontDescription, color: PlatformColor) {
        bridge.wsu_field_set_font(handle, FontCache.font(font), WSUColor(color))
        checkImplemented("wsu_field_set_font")
    }

    public var isEditable = true {
        didSet {
            guard isEditable != oldValue else { return }
            bridge.wsu_field_set_editable(handle, isEditable)
            checkImplemented("wsu_field_set_editable")
        }
    }

    public var isPlain = false {
        didSet {
            guard isPlain != oldValue else { return }
            bridge.wsu_field_set_plain(handle, isPlain)
            checkImplemented("wsu_field_set_plain")
        }
    }

    public var alignment: TextAlignment = .leading {
        didSet {
            guard alignment != oldValue else { return }
            bridge.wsu_field_set_alignment(handle, Convert.alignment(alignment))
            checkImplemented("wsu_field_set_alignment")
        }
    }

    /// Read from the bridge, which the user's selection moves.
    public var selection: NSRange {
        get {
            var location: Int32 = 0
            var length: Int32 = 0
            bridge.wsu_field_selection(handle, &location, &length)
            checkImplemented("wsu_field_selection")
            return NSRange(location: Int(location), length: Int(length))
        }
        set {
            bridge.wsu_field_set_selection(handle, Int32(clamping: newValue.location), Int32(clamping: newValue.length))
            checkImplemented("wsu_field_set_selection")
        }
    }

    public func insert(_ text: String) {
        text.withCString { bridge.wsu_field_insert(handle, $0) }
        checkImplemented("wsu_field_insert")
    }

    public func contentHeight(forWidth width: Double) -> Double {
        let height = bridge.wsu_field_content_height(handle, width)
        checkImplemented("wsu_field_content_height")
        return height
    }

    public func scrollSelectionToVisible() {
        bridge.wsu_field_scroll_selection_to_visible(handle)
        checkImplemented("wsu_field_scroll_selection_to_visible")
    }

    private var storedWrapsLines = false

    /// An editor wraps by default; a single-line field does not, and its
    /// layout ignores the setting, which reads back as set.
    public var wrapsLines: Bool {
        get { storedWrapsLines }
        set {
            guard newValue != storedWrapsLines else { return }
            storedWrapsLines = newValue
            bridge.wsu_field_set_wraps(handle, newValue)
        }
    }

    /// Nil for the platform's padding. `contentInsets` reads what is in effect.
    public var textInsets: PlatformInsets? {
        didSet {
            guard textInsets != oldValue else { return }
            if let textInsets {
                var insets = WSUInsets(textInsets)
                bridge.wsu_field_set_text_insets(handle, &insets)
            } else {
                bridge.wsu_field_set_text_insets(handle, nil)
            }
        }
    }

    public var showsHorizontalScroller = false {
        didSet {
            guard showsHorizontalScroller != oldValue else { return }
            bridge.wsu_field_set_scrollers(handle, showsHorizontalScroller, showsVerticalScroller)
        }
    }

    public var showsVerticalScroller = true {
        didSet {
            guard showsVerticalScroller != oldValue else { return }
            bridge.wsu_field_set_scrollers(handle, showsHorizontalScroller, showsVerticalScroller)
        }
    }

    public func scrollRangeToVisible(_ range: NSRange) {
        bridge.wsu_field_scroll_range_to_visible(handle, Int32(clamping: range.location), Int32(clamping: range.length))
    }

    public func lineRect(containing index: Int) -> CGRect {
        CGRect(bridge.wsu_field_line_rect(handle, Int32(clamping: index)))
    }
}

/// The C side of `WSUControlCallbacks`.
enum ControlDispatch {
    static func run(_ context: UnsafeMutableRawPointer?, _ body: @MainActor (BridgeControl) -> Void) {
        MainActor.assumeIsolated {
            guard let control = CallbackBox<BridgeElement>.owner(context) as? BridgeControl else { return }
            body(control)
        }
    }

    static func answer(_ context: UnsafeMutableRawPointer?, _ body: @MainActor (BridgeControl) -> Bool) -> Bool {
        MainActor.assumeIsolated {
            guard let control = CallbackBox<BridgeElement>.owner(context) as? BridgeControl else { return false }
            return body(control)
        }
    }
}
