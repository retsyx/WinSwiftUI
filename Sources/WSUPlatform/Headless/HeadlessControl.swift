import Foundation

/// Windows virtual-key codes the headless platform acts on.
public enum VirtualKey {
    public static let backspace: UInt32 = 0x08
    public static let tab: UInt32 = 0x09
    public static let enter: UInt32 = 0x0D
    public static let escape: UInt32 = 0x1B
    public static let space: UInt32 = 0x20
    public static let pageUp: UInt32 = 0x21
    public static let pageDown: UInt32 = 0x22
    public static let end: UInt32 = 0x23
    public static let home: UInt32 = 0x24
    public static let left: UInt32 = 0x25
    public static let up: UInt32 = 0x26
    public static let right: UInt32 = 0x27
    public static let down: UInt32 = 0x28
    public static let delete: UInt32 = 0x2E
    /// The context-menu (application) key.
    public static let contextMenu: UInt32 = 0x5D
    public static let f10: UInt32 = 0x79
    /// The letter keys: "A" is 0x41.
    public static func letter(_ letter: Character) -> UInt32 {
        UInt32(letter.uppercased().unicodeScalars.first?.value ?? 0)
    }
}

/// A stock control. Everything set through the protocol is recorded as set,
/// and calls no handler. The `user…` methods act as a user would and call
/// the handlers the real control calls, in its order.
///
/// A user can operate a control only when it is in an open window and
/// neither it nor an ancestor is hidden or disabled (`isUserReachable`);
/// otherwise the `user…` methods do nothing and return false.
///
/// A control's own handling of the primary button comes before its input
/// handlers (note 79): the primary button's presses on any control but a
/// progress indicator, the moves while it is so pressed, and the release
/// that ends the press are the control's, and its `pointerDown`,
/// `pointerMoved` and `pointerUp` handlers do not hear them. A press and
/// release inside a button presses it, inside a toggle, check box or toggle
/// button flips it, inside a radio button turns it on, inside a segmented
/// control selects the enabled segment under the pointer, inside a stepper
/// steps it up (top half) or down (bottom half). A slider follows the
/// pointer from press to release. A press on a field focuses it. Pressing
/// captures the pointer, so the release always returns to the control.
/// Other buttons, moves with no button held, and everything on a progress
/// indicator go to the handlers.
///
/// When a control has keyboard focus: Enter or Space presses a button or
/// flips a toggle button, Space flips a toggle or check box and turns a
/// radio button on, the arrow keys step a slider or stepper, or move a
/// picker's or segmented control's selection to the next enabled item.
///
/// A check box's value may be -1, the mixed state; a click or Space turns
/// a mixed check box on.
@MainActor
public class HeadlessControl: HeadlessElement, PlatformControl {
    public let controlKind: ControlKind
    public var handlers = ControlHandlers()
    public var title = ""
    public var image: (any PlatformImage)?
    public var controlSize: ControlSize = .regular
    public var prominence: ControlProminence = .standard
    /// As set, with no clamping. User changes are clamped to the range and
    /// snapped to the step.
    public var value: Double = 0
    public private(set) var minimum: Double = 0
    public private(set) var maximum: Double = 1
    /// Zero for continuous.
    public private(set) var step: Double = 0
    /// Setting them enables every item.
    public var items: [String] = [] {
        didSet { disabledItems = [] }
    }
    public var disabledItems = IndexSet()
    public private(set) var isIndeterminate = false
    public private(set) var isCircular = false
    public private(set) var color = PlatformColor.black
    public private(set) var supportsAlpha = false
    public var menu: (any PlatformMenu)?
    /// The primary button went down on the control and has not come up.
    public private(set) var isPressed = false

    init(platform: HeadlessPlatform, controlKind: ControlKind) {
        self.controlKind = controlKind
        super.init(platform: platform, kind: .control(controlKind))
        isFocusable = controlKind != .progress
    }

    public func setRange(minimum: Double, maximum: Double, step: Double) {
        self.minimum = minimum
        self.maximum = maximum
        self.step = step
    }

    public func setProgressStyle(isIndeterminate: Bool, isCircular: Bool) {
        self.isIndeterminate = isIndeterminate
        self.isCircular = isCircular
    }

    public func setColor(_ color: PlatformColor, supportsAlpha: Bool) {
        self.color = color
        self.supportsAlpha = supportsAlpha
    }

    override public var takesPresses: Bool { true }

    // MARK: Measurement

    /// Height, font size, padding and indicator size for each control size.
    public struct SizeMetrics: Equatable, Sendable {
        public var height: Double
        public var fontSize: Double
        public var padding: Double
        public var indicator: Double
    }

    /// | size    | height | font | padding | indicator |
    /// |---------|--------|------|---------|-----------|
    /// | regular | 32     | 14   | 12      | 20        |
    /// | small   | 24     | 12   | 8       | 16        |
    /// | mini    | 20     | 10   | 6       | 12        |
    /// | large   | 40     | 16   | 16      | 24        |
    public static func sizeMetrics(_ size: ControlSize) -> SizeMetrics {
        switch size {
        case .regular: return SizeMetrics(height: 32, fontSize: 14, padding: 12, indicator: 20)
        case .small: return SizeMetrics(height: 24, fontSize: 12, padding: 8, indicator: 16)
        case .mini: return SizeMetrics(height: 20, fontSize: 10, padding: 6, indicator: 12)
        case .large: return SizeMetrics(height: 40, fontSize: 16, padding: 16, indicator: 24)
        }
    }

    /// The size from a table, with H, F, P and I from `sizeMetrics` and
    /// `text(s)` the width of `s` measured as text of font size F (so
    /// `count × characterWidthFactor × F` for one line). A finite proposed
    /// dimension is written pw or ph; an infinite one falls back to 100.
    ///
    /// | kind                      | width                                        | height |
    /// |---------------------------|----------------------------------------------|--------|
    /// | button, toggle button     | 2P + text(title), + image width (+ 4 with a title) | H |
    /// | toggle                    | 2I, + 8 + text(title) with a title           | H      |
    /// | check box, radio button   | I, + 8 + text(title) with a title            | H      |
    /// | slider, field, secure field | pw                                         | H      |
    /// | text editor               | pw                                           | ph     |
    /// | picker                    | 2P + widest text(item) + I                   | H      |
    /// | segmented                 | sum of 2P + text(item)                       | H      |
    /// | progress bar              | pw                                           | 4      |
    /// | circular progress         | H                                            | H      |
    /// | colour well               | H + 2P                                       | H      |
    /// | stepper                   | I                                            | H      |
    public func measure(_ proposed: CGSize) -> CGSize {
        let m = Self.sizeMetrics(controlSize)
        let pw = proposed.width.isFinite ? Double(proposed.width) : 100
        let ph = proposed.height.isFinite ? Double(proposed.height) : 100
        func text(_ string: String) -> Double { textWidth(string, fontSize: m.fontSize) }
        func labelled(_ indicator: Double) -> Double { title.isEmpty ? indicator : indicator + 8 + text(title) }
        switch controlKind {
        case .button, .toggleButton:
            var width = 2 * m.padding + text(title)
            if let image { width += Double(image.size.width) + (title.isEmpty ? 0 : 4) }
            return CGSize(width: width, height: m.height)
        case .toggle:
            return CGSize(width: labelled(2 * m.indicator), height: m.height)
        case .checkBox, .radioButton:
            return CGSize(width: labelled(m.indicator), height: m.height)
        case .slider, .textField, .secureField:
            return CGSize(width: pw, height: m.height)
        case .textEditor:
            return CGSize(width: pw, height: ph)
        case .picker:
            return CGSize(width: 2 * m.padding + (items.map(text).max() ?? 0) + m.indicator, height: m.height)
        case .segmented:
            return CGSize(width: items.reduce(0) { $0 + 2 * m.padding + text($1) }, height: m.height)
        case .progress:
            return isCircular ? CGSize(width: m.height, height: m.height) : CGSize(width: pw, height: 4)
        case .colorWell:
            return CGSize(width: m.height + 2 * m.padding, height: m.height)
        case .stepper:
            return CGSize(width: m.indicator, height: m.height)
        }
    }

    func textWidth(_ string: String, fontSize: Double) -> Double {
        let run = TextRun(string, font: FontDescription(size: fontSize), color: .black)
        let size = platform.measureText([run], options: TextLayoutOptions(),
                                        proposed: CGSize(width: CGFloat.infinity, height: .infinity))
        return Double(size.width)
    }

    /// From a table, with H, F, P and I from `sizeMetrics`, L the line
    /// height of the size's font (`lineHeightFactor × F`), and v = (H − L) / 2:
    ///
    /// | kind                                   | top   | leading | bottom | trailing |
    /// |----------------------------------------|-------|---------|--------|----------|
    /// | button, toggle button, segmented, field, secure field | v | P | v | P |
    /// | check box, radio button                | v     | I + 8   | v      | 0        |
    /// | toggle                                 | v     | 2I + 8  | v      | 0        |
    /// | picker                                 | v     | P       | v      | P + I    |
    /// | text editor                            | P / 2 | P       | P / 2  | P        |
    /// | slider, stepper, progress, colour well | 0     | 0       | 0      | 0        |
    ///
    /// A field's `textInsets`, when set, replace its row.
    public var contentInsets: PlatformInsets {
        let m = Self.sizeMetrics(controlSize)
        let v = (m.height - platform.lineHeightFactor * m.fontSize) / 2
        switch controlKind {
        case .button, .toggleButton, .segmented, .textField, .secureField:
            return PlatformInsets(top: v, leading: m.padding, bottom: v, trailing: m.padding)
        case .checkBox, .radioButton:
            return PlatformInsets(top: v, leading: m.indicator + 8, bottom: v, trailing: 0)
        case .toggle:
            return PlatformInsets(top: v, leading: 2 * m.indicator + 8, bottom: v, trailing: 0)
        case .picker:
            return PlatformInsets(top: v, leading: m.padding, bottom: v, trailing: m.padding + m.indicator)
        case .textEditor:
            return PlatformInsets(top: m.padding / 2, leading: m.padding, bottom: m.padding / 2, trailing: m.padding)
        case .slider, .stepper, .progress, .colorWell:
            return .zero
        }
    }

    // MARK: The user

    /// The control is in an open window, and neither it nor an ancestor is
    /// hidden or disabled.
    public var isUserReachable: Bool {
        headlessWindow != nil && isEffectivelyVisible && isEffectivelyEnabled
    }

    /// Presses a button (calling `activated`, or opening its menu if it has
    /// one), flips a toggle, check box or toggle button, or turns a radio
    /// button on (calling `valueChanged` when the value changes).
    @discardableResult
    public func userPresses() -> Bool {
        guard isUserReachable else { return false }
        switch controlKind {
        case .button: performPress()
        case .toggle, .checkBox, .toggleButton: flip()
        case .radioButton: change(to: 1)
        default: preconditionFailure("HeadlessControl.userPresses: a \(controlKind) cannot be pressed")
        }
        return true
    }

    /// Sets a toggle, check box or toggle button (0 or 1), turns a radio
    /// button on (1: a user cannot turn one off), sets a slider (as a drag to
    /// the value: `editingChanged(true)`, `valueChanged`,
    /// `editingChanged(false)`), a stepper, or a picker's or segmented
    /// control's selected index. Values are clamped to the range and snapped
    /// to the step. `valueChanged` is called only when the value changes.
    /// Returns false, changing nothing, for a disabled item.
    @discardableResult
    public func userSetsValue(_ newValue: Double) -> Bool {
        guard isUserReachable else { return false }
        switch controlKind {
        case .toggle, .checkBox, .toggleButton:
            precondition(newValue == 0 || newValue == 1, "HeadlessControl.userSetsValue: a \(controlKind) is 0 or 1")
            change(to: newValue)
        case .radioButton:
            precondition(newValue == 1, "HeadlessControl.userSetsValue: a user turns a radio button on, never off")
            change(to: 1)
        case .slider:
            handlers.editingChanged?(true)
            change(to: snapped(newValue))
            handlers.editingChanged?(false)
        case .stepper:
            change(to: snapped(newValue))
        case .picker, .segmented:
            let index = Int(newValue)
            precondition(Double(index) == newValue && items.indices.contains(index),
                         "HeadlessControl.userSetsValue: \(newValue) is not an index of \(items)")
            guard !disabledItems.contains(index) else { return false }
            change(to: newValue)
        default:
            preconditionFailure("HeadlessControl.userSetsValue: a \(controlKind) has no value a user sets")
        }
        return true
    }

    /// Selects an item of a picker or segmented control.
    @discardableResult
    public func userSelects(index: Int) -> Bool {
        precondition(controlKind == .picker || controlKind == .segmented,
                     "HeadlessControl.userSelects: a \(controlKind) has no items to select")
        return userSetsValue(Double(index))
    }

    /// Drags a slider through the values in order: `editingChanged(true)`,
    /// `valueChanged` for each value that changes the slider's, then
    /// `editingChanged(false)`.
    @discardableResult
    public func userDragsSlider(through values: [Double]) -> Bool {
        precondition(controlKind == .slider, "HeadlessControl.userDragsSlider: this is a \(controlKind)")
        guard isUserReachable else { return false }
        handlers.editingChanged?(true)
        for value in values { change(to: snapped(value)) }
        handlers.editingChanged?(false)
        return true
    }

    /// Steps a stepper up by its step, within its range.
    @discardableResult
    public func userIncrements() -> Bool {
        precondition(controlKind == .stepper, "HeadlessControl.userIncrements: this is a \(controlKind)")
        guard isUserReachable else { return false }
        change(to: snapped(value + step))
        return true
    }

    /// Steps a stepper down by its step, within its range.
    @discardableResult
    public func userDecrements() -> Bool {
        precondition(controlKind == .stepper, "HeadlessControl.userDecrements: this is a \(controlKind)")
        guard isUserReachable else { return false }
        change(to: snapped(value - step))
        return true
    }

    /// Picks a colour in a colour well: records it and calls `colorChanged`
    /// when it differs.
    @discardableResult
    public func userChoosesColor(_ newColor: PlatformColor) -> Bool {
        precondition(controlKind == .colorWell, "HeadlessControl.userChoosesColor: this is a \(controlKind)")
        guard isUserReachable else { return false }
        if newColor != color {
            color = newColor
            handlers.colorChanged?(newColor)
        }
        return true
    }

    // MARK: Behaviour

    func performPress() {
        if let menu {
            guard let menu = menu as? HeadlessMenu else {
                preconditionFailure("HeadlessControl: the button's menu is a \(type(of: menu)), not a headless menu")
            }
            menu.popUp(at: CGPoint(x: 0, y: frame.height), in: self)
        } else {
            handlers.activated?()
        }
    }

    func flip() {
        change(to: value == 1 ? 0 : 1)
    }

    func change(to newValue: Double) {
        guard newValue != value else { return }
        value = newValue
        handlers.valueChanged?(newValue)
    }

    /// Clamped to the range, then snapped to the nearest step from the minimum.
    func snapped(_ candidate: Double) -> Double {
        var result = min(max(candidate, minimum), maximum)
        if step > 0 {
            result = minimum + ((result - minimum) / step).rounded() * step
            result = min(result, maximum)
        }
        return result
    }

    private func sliderValue(at location: CGPoint) -> Double {
        let width = Double(frame.width)
        let fraction = width > 0 ? min(max(Double(location.x) / width, 0), 1) : 0
        return snapped(minimum + fraction * (maximum - minimum))
    }

    /// The control's own response to a pointer event its handlers left
    /// unhandled. Returns whether it consumed the event.
    func builtInPointer(_ event: PointerEvent, phase: HeadlessWindow.PointerPhase) -> Bool {
        guard controlKind != .progress else { return false }
        switch phase {
        case .down:
            guard event.button == .primary else { return false }
            isPressed = true
            capturePointer()
            if controlKind == .slider {
                handlers.editingChanged?(true)
                change(to: sliderValue(at: event.location))
            }
            return true
        case .moved:
            guard isPressed else { return false }
            if controlKind == .slider { change(to: sliderValue(at: event.location)) }
            return true
        case .up:
            guard event.button == .primary, isPressed else { return false }
            isPressed = false
            let inside = bounds.contains(event.location)
            switch controlKind {
            case .slider:
                change(to: sliderValue(at: event.location))
                handlers.editingChanged?(false)
            case .button:
                if inside { performPress() }
            case .toggle, .checkBox, .toggleButton:
                if inside { flip() }
            case .radioButton:
                if inside { change(to: 1) }
            case .segmented:
                if inside && !items.isEmpty && frame.width > 0 {
                    let segment = Int(Double(event.location.x) / (Double(frame.width) / Double(items.count)))
                    let index = min(max(segment, 0), items.count - 1)
                    if !disabledItems.contains(index) { change(to: Double(index)) }
                }
            case .stepper:
                if inside { change(to: snapped(Double(event.location.y) < Double(frame.height) / 2 ? value + step : value - step)) }
            default:
                break
            }
            return true
        }
    }

    /// A cancelled press leaves the control unpressed, with no action; a
    /// slider's drag ends (`editingChanged(false)`).
    override func pointerWasCanceled() {
        super.pointerWasCanceled()
        guard isPressed else { return }
        isPressed = false
        if controlKind == .slider { handlers.editingChanged?(false) }
    }

    /// The control's own response to a key while it has focus, before its
    /// input handlers. Returns whether it consumed the key.
    func builtInKeyDown(_ event: KeyEvent) -> Bool {
        let key = event.virtualKey
        switch controlKind {
        case .button:
            if key == VirtualKey.enter || key == VirtualKey.space {
                performPress()
                return true
            }
        case .toggle, .checkBox:
            if key == VirtualKey.space {
                flip()
                return true
            }
        case .toggleButton:
            if key == VirtualKey.space || key == VirtualKey.enter {
                flip()
                return true
            }
        case .radioButton:
            if key == VirtualKey.space {
                change(to: 1)
                return true
            }
        case .slider:
            let delta = step > 0 ? step : (maximum - minimum) / 100
            if key == VirtualKey.left || key == VirtualKey.down {
                change(to: snapped(value - delta))
                return true
            }
            if key == VirtualKey.right || key == VirtualKey.up {
                change(to: snapped(value + delta))
                return true
            }
        case .stepper:
            if key == VirtualKey.up {
                change(to: snapped(value + step))
                return true
            }
            if key == VirtualKey.down {
                change(to: snapped(value - step))
                return true
            }
        case .picker, .segmented:
            guard !items.isEmpty else { return false }
            let backward = key == VirtualKey.left || key == VirtualKey.up
            guard backward || key == VirtualKey.right || key == VirtualKey.down else { return false }
            // The next enabled item that way; none leaves the selection.
            let start = Int(value)
            var index = backward ? min(start - 1, items.count - 1) : max(start + 1, 0)
            while items.indices.contains(index) && disabledItems.contains(index) { index += backward ? -1 : 1 }
            if items.indices.contains(index) { change(to: Double(index)) }
            return true
        default:
            break
        }
        return false
    }

    override var descriptionDetails: [String] {
        var details: [String] = []
        if !title.isEmpty { details.append(Self.quoted(title)) }
        switch controlKind {
        case .toggle, .checkBox, .radioButton, .toggleButton, .slider, .stepper, .progress:
            details.append("value=\(HeadlessGeometry.format(value))")
        case .picker, .segmented:
            details.append("selected=\(HeadlessGeometry.format(value))")
            details.append("items=[\(items.map(Self.quoted).joined(separator: ", "))]")
            if !disabledItems.isEmpty { details.append("disabled-items=\(disabledItems.map(String.init))") }
        default:
            break
        }
        if menu != nil { details.append("menu") }
        return details
    }
}

// MARK: Fields

/// A text field, secure field or text editor.
///
/// Typing goes through the window's key routing: `keyPreview`, then menu
/// shortcuts, then the field. For a key the field receives:
///
/// 1. Enter, Escape, Tab, the arrow keys, Home, End, Page Up and Page Down
///    go to `command` first; if it returns true the key is consumed.
/// 2. The field's own editing: printable characters replace the selection;
///    Backspace and Delete delete; Left and Right move the insertion point;
///    Ctrl+A, C, X and V select all, copy, cut and paste through the
///    platform's clipboard (a secure field does not copy). Enter calls
///    `activated` in a field and inserts "\n" in an editor. Escape, Tab, Up,
///    Down and keys the field does not use are left unhandled.
/// 3. Unhandled keys continue to the field's `keyDown` and its ancestors.
///
/// An edit by the user calls, in order: `editingChanged(true)` if no edit
/// session is open, `textChanged`, `selectionChanged`. The session closes,
/// with `editingChanged(false)`, when the field loses focus or Enter commits
/// a single-line field (before `activated`).
@MainActor
public final class HeadlessField: HeadlessControl, PlatformField {
    /// A line break set as "\r\n" or "\r" is kept as "\n" (note 87). Setting
    /// it clamps the selection to the new text.
    public var text = "" {
        didSet {
            let normalized = Self.normalizingLineBreaks(text)
            if normalized != text {
                text = normalized
                return
            }
            selection = Self.clamp(selection, in: text)
        }
    }
    public var placeholder = ""
    public private(set) var font: FontDescription?
    public private(set) var textColor: PlatformColor?
    public var isEditable = true
    public var isPlain = false
    public var alignment: TextAlignment = .leading
    /// In UTF-16 units, clamped to the text; a boundary inside a surrogate
    /// pair moves to the pair's start (note 88).
    public var selection = NSRange(location: 0, length: 0) {
        didSet {
            let clamped = Self.clamp(selection, in: text)
            if clamped != selection { selection = clamped }
        }
    }
    /// Every string passed to `insert`, in order.
    public private(set) var insertions: [String] = []
    public private(set) var scrollSelectionToVisibleCount = 0
    /// For an editor; on by default. A single-line field keeps it, and ignores it.
    public var wrapsLines: Bool
    public var textInsets: PlatformInsets?
    public var showsHorizontalScroller = false
    public var showsVerticalScroller = true
    /// Every range passed to `scrollRangeToVisible`, in order, clamped to the text.
    public private(set) var rangesScrolledToVisible: [NSRange] = []
    /// A user edit session is open: `editingChanged(true)` was called and
    /// `editingChanged(false)` not yet.
    public private(set) var isEditing = false

    override init(platform: HeadlessPlatform, controlKind: ControlKind) {
        wrapsLines = controlKind == .textEditor
        super.init(platform: platform, controlKind: controlKind)
    }

    public func setFont(_ font: FontDescription, color: PlatformColor) {
        self.font = font
        textColor = color
    }

    /// The set font, or the system font at the control size's font size.
    public var effectiveFont: FontDescription {
        font ?? FontDescription(size: Self.sizeMetrics(controlSize).fontSize)
    }

    /// `textInsets` when set, otherwise the control table's.
    override public var contentInsets: PlatformInsets {
        textInsets ?? super.contentInsets
    }

    /// Replaces the selection and leaves the insertion point after the new
    /// text. Calls no handler: it is a programmatic change.
    public func insert(_ string: String) {
        insertions.append(string)
        replace(selection, with: string)
    }

    /// The height of the text in the field's font at `width` (at any width
    /// in an editor that does not wrap, and in a single-line field), measured
    /// as the platform measures text; one line for empty text.
    public func contentHeight(forWidth width: Double) -> Double {
        Double(platform.measureText(layoutRuns, options: TextLayoutOptions(alignment: alignment),
                                    proposed: CGSize(width: layoutWidth(width), height: .infinity)).height)
    }

    public func scrollSelectionToVisible() {
        scrollSelectionToVisibleCount += 1
    }

    /// Records the range; the headless platform scrolls nothing.
    public func scrollRangeToVisible(_ range: NSRange) {
        rangesScrolledToVisible.append(Self.clamp(range, in: text))
    }

    /// The line in the field's text laid out as `contentHeight` lays it out,
    /// at the frame's width less the content insets (or any width, when the
    /// lines do not wrap), found as `HeadlessPlatform.textLineRect` finds it.
    public func lineRect(containing index: Int) -> CGRect {
        let insets = contentInsets
        let width = layoutWidth(Double(frame.width) - insets.leading - insets.trailing)
        return platform.textLineRect(layoutRuns, options: TextLayoutOptions(alignment: alignment),
                                     proposed: CGSize(width: width, height: .infinity), index: index)
    }

    private var layoutRuns: [TextRun] { [TextRun(text, font: effectiveFont, color: textColor ?? .black)] }

    /// The width text wraps at: `width` in an editor that wraps, infinity otherwise.
    private func layoutWidth(_ width: Double) -> Double {
        controlKind == .textEditor && wrapsLines ? max(0, width) : .infinity
    }

    // MARK: The user

    /// Focuses the field as a click would (activating its window), then
    /// types each character as a key press through the window: "\n" or "\r"
    /// is Enter, "\t" Tab, "\u{1B}" Escape, "\u{8}" Backspace, "\u{7F}"
    /// Delete. Returns false, doing nothing, when the field is not reachable.
    @discardableResult
    public func userTypes(_ string: String) -> Bool {
        guard let window = prepareForKeyboard("userTypes") else { return false }
        window.userTypes(string)
        return true
    }

    /// Focuses the field as a click would, then presses one key through the window.
    @discardableResult
    public func userPressesKey(_ virtualKey: UInt32, characters: String = "", modifiers: Modifiers? = nil) -> Bool {
        guard let window = prepareForKeyboard("userPressesKey") else { return false }
        window.userPressesKey(virtualKey, characters: characters, modifiers: modifiers)
        return true
    }

    /// The user selects a range (in UTF-16 units). Calls `selectionChanged`
    /// when the selection moves.
    @discardableResult
    public func userSelects(_ range: NSRange) -> Bool {
        guard isUserReachable else { return false }
        setUserSelection(range)
        return true
    }

    private func prepareForKeyboard(_ method: String) -> HeadlessWindow? {
        guard isUserReachable, let window = headlessWindow else { return nil }
        window.requireUsable("HeadlessField.\(method)")
        if !window.isActive { window.activate() }
        if !isFocused {
            precondition(focus(), "HeadlessField.\(method): the field cannot take focus (isFocusable is off)")
        }
        return window
    }

    // MARK: Behaviour

    /// Within the text, with each end moved off the middle of a surrogate pair to its start.
    static func clamp(_ range: NSRange, in text: String) -> NSRange {
        let units = Array(text.utf16)
        let count = units.count
        func boundary(_ offset: Int) -> Int {
            let clamped = min(max(0, offset), count)
            return clamped > 0 && clamped < count && UTF16.isTrailSurrogate(units[clamped])
                && UTF16.isLeadSurrogate(units[clamped - 1]) ? clamped - 1 : clamped
        }
        let location = boundary(range.location)
        let end = max(location, boundary(min(max(0, range.location), count) + min(max(0, range.length), count)))
        return NSRange(location: location, length: end - location)
    }

    static func normalizingLineBreaks(_ text: String) -> String {
        guard text.utf16.contains(0x0D) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    private func replace(_ range: NSRange, with inserted: String) {
        let string = Self.normalizingLineBreaks(inserted)
        let target = Self.clamp(range, in: text)
        var units = Array(text.utf16)
        units.replaceSubrange(target.location..<(target.location + target.length), with: Array(string.utf16))
        text = String(decoding: units, as: UTF16.self)
        selection = NSRange(location: target.location + string.utf16.count, length: 0)
    }

    private func userEdit(replacing range: NSRange, with string: String) {
        if !isEditing {
            isEditing = true
            handlers.editingChanged?(true)
        }
        replace(range, with: string)
        handlers.textChanged?(text)
        handlers.selectionChanged?(selection)
    }

    private func setUserSelection(_ range: NSRange) {
        let clamped = Self.clamp(range, in: text)
        guard clamped != selection else { return }
        selection = clamped
        handlers.selectionChanged?(selection)
    }

    /// Closes the user's edit session, if one is open.
    func endEditing() {
        guard isEditing else { return }
        isEditing = false
        handlers.editingChanged?(false)
    }

    /// UTF-16 offsets of the character boundaries, from 0 to the length.
    private var boundaries: [Int] {
        var offsets = [0]
        var offset = 0
        for character in text {
            offset += character.utf16.count
            offsets.append(offset)
        }
        return offsets
    }

    private var selectedText: String {
        let range = Self.clamp(selection, in: text)
        let units = Array(text.utf16)[range.location..<(range.location + range.length)]
        return String(decoding: units, as: UTF16.self)
    }

    private static let commandKeys: Set<UInt32> = [
        VirtualKey.enter, VirtualKey.escape, VirtualKey.tab,
        VirtualKey.left, VirtualKey.up, VirtualKey.right, VirtualKey.down,
        VirtualKey.home, VirtualKey.end, VirtualKey.pageUp, VirtualKey.pageDown,
    ]

    static func isPrintable(_ characters: String) -> Bool {
        !characters.isEmpty && characters.unicodeScalars.allSatisfy {
            !($0.value < 0x20 || $0.value == 0x7F || (0x80...0x9F).contains($0.value))
        }
    }

    override func builtInKeyDown(_ event: KeyEvent) -> Bool {
        let key = event.virtualKey
        if Self.commandKeys.contains(key), let command = handlers.command, command(event) { return true }

        let shortcutModifiers = event.modifiers.intersection([.control, .alt, .windows])
        if shortcutModifiers == .control {
            switch key {
            case VirtualKey.letter("A"):
                setUserSelection(NSRange(location: 0, length: text.utf16.count))
                return true
            case VirtualKey.letter("C"):
                if controlKind != .secureField && selection.length > 0 { platform.headlessClipboard.setString(selectedText) }
                return true
            case VirtualKey.letter("X"):
                if controlKind != .secureField && selection.length > 0 {
                    platform.headlessClipboard.setString(selectedText)
                    if isEditable { userEdit(replacing: selection, with: "") }
                }
                return true
            case VirtualKey.letter("V"):
                if isEditable, let pasted = platform.headlessClipboard.string, !pasted.isEmpty {
                    userEdit(replacing: selection, with: pasted)
                }
                return true
            default:
                return false
            }
        }

        switch key {
        case VirtualKey.enter:
            if controlKind == .textEditor {
                guard isEditable else { return false }
                userEdit(replacing: selection, with: "\n")
                return true
            }
            endEditing()
            handlers.activated?()
            return true
        case VirtualKey.backspace:
            guard isEditable else { return false }
            if selection.length > 0 {
                userEdit(replacing: selection, with: "")
            } else if selection.location > 0 {
                let start = boundaries.last { $0 < selection.location } ?? 0
                userEdit(replacing: NSRange(location: start, length: selection.location - start), with: "")
            }
            return true
        case VirtualKey.delete:
            guard isEditable else { return false }
            if selection.length > 0 {
                userEdit(replacing: selection, with: "")
            } else if selection.location < text.utf16.count {
                let end = boundaries.first { $0 > selection.location } ?? text.utf16.count
                userEdit(replacing: NSRange(location: selection.location, length: end - selection.location), with: "")
            }
            return true
        case VirtualKey.left:
            if selection.length > 0 {
                setUserSelection(NSRange(location: selection.location, length: 0))
            } else {
                setUserSelection(NSRange(location: boundaries.last { $0 < selection.location } ?? 0, length: 0))
            }
            return true
        case VirtualKey.right:
            if selection.length > 0 {
                setUserSelection(NSRange(location: selection.location + selection.length, length: 0))
            } else {
                let end = boundaries.first { $0 > selection.location } ?? text.utf16.count
                setUserSelection(NSRange(location: end, length: 0))
            }
            return true
        default:
            break
        }

        let typesText = shortcutModifiers.isEmpty || shortcutModifiers == [.control, .alt]
        if isEditable && typesText && Self.isPrintable(event.characters) {
            userEdit(replacing: selection, with: event.characters)
            return true
        }
        return false
    }

    override func builtInPointer(_ event: PointerEvent, phase: HeadlessWindow.PointerPhase) -> Bool {
        switch phase {
        case .down:
            guard event.button == .primary else { return false }
            if !isFocused { focus() }
            return true
        case .up:
            return event.button == .primary
        case .moved:
            return false
        }
    }

    override var descriptionDetails: [String] {
        var details = [Self.quoted(controlKind == .secureField ? String(repeating: "•", count: text.count) : text)]
        if !placeholder.isEmpty { details.append("placeholder=\(Self.quoted(placeholder))") }
        if !isEditable { details.append("read-only") }
        if isEditing { details.append("editing") }
        return details
    }
}
