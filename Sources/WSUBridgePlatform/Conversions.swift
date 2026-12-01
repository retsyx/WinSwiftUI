import CWSUBridge
import Foundation
import ShimSupport
import WSUPlatform

// Converting the protocols' values to the header's and back, field by field.
// An enum case the bridge does not have is a programming error and stops
// the process with its name.

// MARK: Geometry and colour

extension WSUPoint {
    init(_ point: CGPoint) { self.init(x: Double(point.x), y: Double(point.y)) }
}

extension WSUSize {
    init(_ size: CGSize) { self.init(width: Double(size.width), height: Double(size.height)) }
}

extension WSURect {
    init(_ rect: CGRect) {
        self.init(x: Double(rect.origin.x), y: Double(rect.origin.y), width: Double(rect.size.width),
                  height: Double(rect.size.height))
    }
}

extension CGPoint {
    init(_ point: WSUPoint) { self.init(x: point.x, y: point.y) }
}

extension CGSize {
    init(_ size: WSUSize) { self.init(width: size.width, height: size.height) }
}

extension CGRect {
    init(_ rect: WSURect) { self.init(x: rect.x, y: rect.y, width: rect.width, height: rect.height) }
}

extension WSUColor {
    init(_ color: PlatformColor) { self.init(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha) }
}

extension PlatformColor {
    init(_ color: WSUColor) { self.init(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha) }
}

extension WSUTransform {
    init(_ t: PlatformTransform) { self.init(a: t.a, b: t.b, c: t.c, d: t.d, tx: t.tx, ty: t.ty) }
}

extension WSUInsets {
    init(_ insets: PlatformInsets) {
        self.init(top: insets.top, leading: insets.leading, bottom: insets.bottom, trailing: insets.trailing)
    }
}

extension PlatformInsets {
    init(_ insets: WSUInsets) {
        self.init(top: insets.top, leading: insets.leading, bottom: insets.bottom, trailing: insets.trailing)
    }
}

extension WSUKeyShortcut {
    init(_ shortcut: KeyShortcut?) {
        self.init(key: shortcut?.virtualKey ?? 0, modifiers: shortcut?.modifiers.rawValue ?? 0)
    }
}

// MARK: Enumerations

enum Convert {
    static func elementKind(_ kind: ElementKind) -> WSUElementKind {
        switch kind {
        case .container: return WSUElementContainer
        case .text: return WSUElementText
        case .shape: return WSUElementShape
        case .image: return WSUElementImage
        case .canvas: return WSUElementCanvas
        case .swapChain: return WSUElementSwapChain
        case .scroll: return WSUElementScroll
        case .control(let control):
            switch control {
            case .button: return WSUElementButton
            case .toggle: return WSUElementToggle
            case .checkBox: return WSUElementCheckBox
            case .slider: return WSUElementSlider
            case .textField: return WSUElementTextField
            case .textEditor: return WSUElementTextEditor
            case .secureField: return WSUElementSecureField
            case .picker: return WSUElementPicker
            case .segmented: return WSUElementSegmented
            case .progress: return WSUElementProgress
            case .colorWell: return WSUElementColorWell
            case .stepper: return WSUElementStepper
            case .radioButton: return WSUElementRadioButton
            case .toggleButton: return WSUElementToggleButton
            }
        }
    }

    /// The protocols' kind for a kind the bridge reports.
    static func elementKind(_ kind: WSUElementKind) -> ElementKind {
        switch kind {
        case WSUElementContainer: return .container
        case WSUElementText: return .text
        case WSUElementShape: return .shape
        case WSUElementImage: return .image
        case WSUElementCanvas: return .canvas
        case WSUElementSwapChain: return .swapChain
        case WSUElementScroll: return .scroll
        case WSUElementButton: return .control(.button)
        case WSUElementToggle: return .control(.toggle)
        case WSUElementCheckBox: return .control(.checkBox)
        case WSUElementSlider: return .control(.slider)
        case WSUElementTextField: return .control(.textField)
        case WSUElementTextEditor: return .control(.textEditor)
        case WSUElementSecureField: return .control(.secureField)
        case WSUElementPicker: return .control(.picker)
        case WSUElementSegmented: return .control(.segmented)
        case WSUElementProgress: return .control(.progress)
        case WSUElementColorWell: return .control(.colorWell)
        case WSUElementStepper: return .control(.stepper)
        case WSUElementRadioButton: return .control(.radioButton)
        case WSUElementToggleButton: return .control(.toggleButton)
        default: fatalError("WinSwiftUI: the bridge reported element kind \(kind.rawValue), which WSUPlatform does not have")
        }
    }

    static func theme(_ theme: PlatformTheme) -> WSUTheme {
        switch theme {
        case .system: return WSUThemeSystem
        case .light: return WSUThemeLight
        case .dark: return WSUThemeDark
        }
    }

    static func cursor(_ cursor: PlatformCursor) -> WSUCursor {
        switch cursor {
        case .arrow: return WSUCursorArrow
        case .iBeam: return WSUCursorIBeam
        case .pointingHand: return WSUCursorPointingHand
        case .openHand: return WSUCursorOpenHand
        case .closedHand: return WSUCursorClosedHand
        case .crosshair: return WSUCursorCrosshair
        case .resizeLeftRight: return WSUCursorResizeLeftRight
        case .resizeUpDown: return WSUCursorResizeUpDown
        case .notAllowed: return WSUCursorNotAllowed
        }
    }

    static func role(_ role: AccessibilityRole) -> WSUAccessibilityRole {
        switch role {
        case .none: return WSUAccessibilityRoleNone
        case .button: return WSUAccessibilityRoleButton
        case .text: return WSUAccessibilityRoleText
        case .image: return WSUAccessibilityRoleImage
        case .group: return WSUAccessibilityRoleGroup
        case .list: return WSUAccessibilityRoleList
        case .listItem: return WSUAccessibilityRoleListItem
        case .header: return WSUAccessibilityRoleHeader
        case .toggle: return WSUAccessibilityRoleToggle
        case .slider: return WSUAccessibilityRoleSlider
        case .link: return WSUAccessibilityRoleLink
        }
    }

    static func toggleState(_ state: AccessibilityToggleState) -> WSUAccessibilityToggleState {
        switch state {
        case .none: return WSUAccessibilityToggleNone
        case .off: return WSUAccessibilityToggleOff
        case .on: return WSUAccessibilityToggleOn
        case .mixed: return WSUAccessibilityToggleMixed
        }
    }

    static func alignment(_ alignment: TextAlignment) -> WSUTextAlignment {
        switch alignment {
        case .leading: return WSUTextAlignmentLeading
        case .center: return WSUTextAlignmentCenter
        case .trailing: return WSUTextAlignmentTrailing
        }
    }

    static func truncation(_ truncation: TextTruncation) -> WSUTruncation {
        switch truncation {
        case .tail: return WSUTruncationTail
        case .head: return WSUTruncationHead
        case .middle: return WSUTruncationMiddle
        case .clip: return WSUTruncationClip
        }
    }

    static func design(_ design: FontDesign) -> WSUFontDesign {
        switch design {
        case .default: return WSUFontDesignDefault
        case .monospaced: return WSUFontDesignMonospaced
        case .rounded: return WSUFontDesignRounded
        case .serif: return WSUFontDesignSerif
        }
    }

    static func lineCap(_ cap: LineCap) -> WSULineCap {
        switch cap {
        case .butt: return WSULineCapButt
        case .round: return WSULineCapRound
        case .square: return WSULineCapSquare
        }
    }

    static func lineJoin(_ join: LineJoin) -> WSULineJoin {
        switch join {
        case .miter: return WSULineJoinMiter
        case .round: return WSULineJoinRound
        case .bevel: return WSULineJoinBevel
        }
    }

    static func pixelFormat(_ format: PixelFormat) -> WSUPixelFormat {
        switch format {
        case .bgra8Premultiplied: return WSUPixelFormatBGRA8Premultiplied
        case .rgba8Premultiplied: return WSUPixelFormatRGBA8Premultiplied
        }
    }

    static func interpolation(_ interpolation: ImageInterpolation) -> WSUImageInterpolation {
        switch interpolation {
        case .default: return WSUImageInterpolationDefault
        case .none: return WSUImageInterpolationNone
        case .high: return WSUImageInterpolationHigh
        }
    }

    static func controlSize(_ size: ControlSize) -> WSUControlSize {
        switch size {
        case .regular: return WSUControlSizeRegular
        case .small: return WSUControlSizeSmall
        case .mini: return WSUControlSizeMini
        case .large: return WSUControlSizeLarge
        }
    }

    static func prominence(_ prominence: ControlProminence) -> WSUControlProminence {
        switch prominence {
        case .standard: return WSUControlProminenceStandard
        case .prominent: return WSUControlProminenceProminent
        case .borderless: return WSUControlProminenceBorderless
        case .destructive: return WSUControlProminenceDestructive
        }
    }

    static func edge(_ edge: PopoverEdge) -> WSUEdge {
        switch edge {
        case .top: return WSUEdgeTop
        case .leading: return WSUEdgeLeading
        case .bottom: return WSUEdgeBottom
        case .trailing: return WSUEdgeTrailing
        }
    }

    static func alertStyle(_ style: AlertStyle) -> WSUAlertStyle {
        switch style {
        case .informational: return WSUAlertStyleInformational
        case .warning: return WSUAlertStyleWarning
        case .critical: return WSUAlertStyleCritical
        }
    }

    static func buttonRole(_ role: AlertButtonRole) -> WSUAlertButtonRole {
        switch role {
        case .default: return WSUAlertButtonDefault
        case .cancel: return WSUAlertButtonCancel
        case .destructive: return WSUAlertButtonDestructive
        }
    }

    static func menuItemState(_ state: MenuItemState) -> WSUMenuItemState {
        switch state {
        case .off: return WSUMenuItemStateOff
        case .on: return WSUMenuItemStateOn
        case .mixed: return WSUMenuItemStateMixed
        }
    }

    static func device(_ device: WSUPointerDevice) -> PointerDevice {
        switch device {
        case WSUPointerDeviceMouse: return .mouse
        case WSUPointerDeviceTouchpad: return .touchpad
        case WSUPointerDeviceTouch: return .touch
        case WSUPointerDevicePen: return .pen
        default: fatalError("WinSwiftUI: the bridge reported pointer device \(device.rawValue), which WSUPlatform does not have")
        }
    }
}

// MARK: Events

// An event struct a DLL of version 1 passes ends before the fields version 2
// added (the header's opening comment): those are read only from a DLL of
// version 2 or later, and are zero ("as before") otherwise.

/// The event the bridge passed, whole from a DLL of `version` or later; from
/// an older DLL, its first `length` bytes, the rest zero.
private func readEvent<Event>(_ pointer: UnsafePointer<Event>, _ empty: Event, fieldsUpTo length: Int?,
                              since version: Int32) -> Event {
    guard bridgeVersion < version, let length else { return pointer.pointee }
    var event = empty
    withUnsafeMutableBytes(of: &event) { $0.copyMemory(from: UnsafeRawBufferPointer(start: pointer, count: length)) }
    return event
}

extension WSUPointerEvent {
    static func read(_ pointer: UnsafePointer<WSUPointerEvent>) -> WSUPointerEvent {
        readEvent(pointer, WSUPointerEvent(), fieldsUpTo: MemoryLayout<WSUPointerEvent>.offset(of: \.activated_window),
                  since: 2)
    }
}

extension WSUScrollEvent {
    static func read(_ pointer: UnsafePointer<WSUScrollEvent>) -> WSUScrollEvent {
        readEvent(pointer, WSUScrollEvent(), fieldsUpTo: MemoryLayout<WSUScrollEvent>.offset(of: \.phase), since: 2)
    }
}

extension WSUMagnifyEvent {
    static func read(_ pointer: UnsafePointer<WSUMagnifyEvent>) -> WSUMagnifyEvent {
        readEvent(pointer, WSUMagnifyEvent(), fieldsUpTo: MemoryLayout<WSUMagnifyEvent>.offset(of: \.phase), since: 2)
    }
}

extension Convert {
    static func phase(_ phase: WSUGesturePhase) -> GesturePhase {
        switch phase {
        case WSUGesturePhaseNone: return .none
        case WSUGesturePhaseBegan: return .began
        case WSUGesturePhaseChanged: return .changed
        case WSUGesturePhaseEnded: return .ended
        case WSUGesturePhaseCancelled: return .cancelled
        default: fatalError("WinSwiftUI: the bridge reported gesture phase \(phase.rawValue), which WSUPlatform does not have")
        }
    }
}

extension PointerEvent {
    init(_ e: WSUPointerEvent) {
        self.init(location: CGPoint(e.location), windowLocation: CGPoint(e.window_location),
                  button: PointerButtons(rawValue: e.button), buttons: PointerButtons(rawValue: e.buttons),
                  modifiers: Modifiers(rawValue: e.modifiers), clickCount: Int(e.click_count),
                  device: Convert.device(e.device), timestamp: e.timestamp, activatedWindow: e.activated_window)
    }
}

extension ScrollEvent {
    init(_ e: WSUScrollEvent) {
        self.init(location: CGPoint(e.location), windowLocation: CGPoint(e.window_location),
                  delta: CGSize(width: e.delta_x, height: e.delta_y), isPrecise: e.is_precise,
                  modifiers: Modifiers(rawValue: e.modifiers), timestamp: e.timestamp, phase: Convert.phase(e.phase),
                  momentumPhase: Convert.phase(e.momentum_phase))
    }
}

extension MagnifyEvent {
    init(_ e: WSUMagnifyEvent) {
        self.init(location: CGPoint(e.location), windowLocation: CGPoint(e.window_location),
                  magnification: e.magnification, modifiers: Modifiers(rawValue: e.modifiers), timestamp: e.timestamp,
                  phase: Convert.phase(e.phase))
    }
}

extension PlatformInsets {
    init(_ insets: WSUInsets) {
        self.init(top: insets.top, leading: insets.leading, bottom: insets.bottom, trailing: insets.trailing)
    }
}

extension KeyEvent {
    init(_ e: WSUKeyEvent) {
        self.init(virtualKey: e.virtual_key, scanCode: e.scan_code,
                  characters: e.characters.map { String(cString: $0) } ?? "",
                  charactersIgnoringModifiers: e.characters_ignoring_modifiers.map { String(cString: $0) } ?? "",
                  modifiers: Modifiers(rawValue: e.modifiers), isRepeat: e.is_repeat, timestamp: e.timestamp)
    }
}

// MARK: Memory for one call

/// Holds C strings and arrays for the length of one call into the bridge,
/// which copies what it is given before returning.
final class CallArena {
    private var releases: [() -> Void] = []

    deinit {
        for release in releases { release() }
    }

    /// A NUL-terminated UTF-8 copy, or NULL for nil.
    func string(_ string: String?) -> UnsafePointer<CChar>? {
        guard let string else { return nil }
        let utf8 = Array(string.utf8CString)
        let pointer = UnsafeMutablePointer<CChar>.allocate(capacity: utf8.count)
        pointer.initialize(from: utf8, count: utf8.count)
        releases.append { pointer.deallocate() }
        return UnsafePointer(pointer)
    }

    /// A copy of the values, or NULL when there are none.
    func array<T>(_ values: [T]) -> UnsafeMutablePointer<T>? {
        guard !values.isEmpty else { return nil }
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: values.count)
        pointer.initialize(from: values, count: values.count)
        releases.append {
            pointer.deinitialize(count: values.count)
            pointer.deallocate()
        }
        return pointer
    }

    /// One value, for a `const T *` argument.
    func value<T>(_ value: T) -> UnsafeMutablePointer<T> {
        array([value])!
    }

    /// A list of strings, as `const char *const *`.
    func strings(_ strings: [String]) -> UnsafeMutablePointer<UnsafePointer<CChar>?>? {
        array(strings.map { self.string($0) })
    }

    // MARK: Values of the interface

    func paint(_ paint: Paint?) -> UnsafeMutablePointer<WSUPaint> {
        var result = WSUPaint()
        func stops(_ stops: [GradientStop]) {
            result.stops = UnsafePointer(array(stops.map { WSUGradientStop(color: WSUColor($0.color), location: $0.location) }))
            result.stop_count = Int32(stops.count)
        }
        switch paint {
        case nil:
            result.kind = WSUPaintNone
        case .color(let color)?:
            result.kind = WSUPaintColor
            result.color = WSUColor(color)
        case .linearGradient(let gradientStops, let start, let end)?:
            result.kind = WSUPaintLinearGradient
            stops(gradientStops)
            result.start = WSUPoint(start)
            result.end = WSUPoint(end)
        case .radialGradient(let gradientStops, let center, let startRadius, let endRadius)?:
            // SwiftUI's single centre is Core Graphics's two circles about one point.
            result.kind = WSUPaintRadialGradient
            stops(gradientStops)
            result.start = WSUPoint(center)
            result.end = WSUPoint(center)
            result.start_radius = startRadius
            result.end_radius = endRadius
        case .angularGradient(let gradientStops, let center, let startAngle, let endAngle)?:
            result.kind = WSUPaintAngularGradient
            stops(gradientStops)
            result.start = WSUPoint(center)
            result.start_angle = startAngle
            result.end_angle = endAngle
        case .material(let thickness)?:
            result.kind = WSUPaintMaterial
            result.material_thickness = Int32(thickness)
        }
        return value(result)
    }

    func strokeStyle(_ style: StrokeStyle) -> UnsafeMutablePointer<WSUStrokeStyle> {
        var result = WSUStrokeStyle()
        result.line_width = style.lineWidth
        result.cap = Convert.lineCap(style.cap)
        result.join = Convert.lineJoin(style.join)
        result.miter_limit = style.miterLimit
        result.dashes = UnsafePointer(array(style.dashes))
        result.dash_count = Int32(style.dashes.count)
        result.dash_phase = style.dashPhase
        return value(result)
    }

    func layoutOptions(_ options: TextLayoutOptions) -> UnsafeMutablePointer<WSUTextLayoutOptions> {
        var result = WSUTextLayoutOptions()
        result.alignment = Convert.alignment(options.alignment)
        result.line_limit = Int32(clamping: options.lineLimit ?? 0)
        result.truncation = Convert.truncation(options.truncation)
        result.line_spacing = options.lineSpacing
        result.minimum_scale_factor = options.minimumScaleFactor
        return value(result)
    }

    func accessibility(_ info: PlatformAccessibility) -> UnsafeMutablePointer<WSUAccessibility> {
        var result = WSUAccessibility()
        result.role = Convert.role(info.role)
        result.label = string(info.label)
        result.value = string(info.value)
        result.hint = string(info.hint)
        result.identifier = string(info.identifier)
        result.hidden = info.isHidden
        result.has_action = info.hasAction
        result.toggle_state = Convert.toggleState(info.toggleState)
        if let range = info.range {
            result.has_range = true
            result.range_value = range.value
            result.range_minimum = range.minimum
            result.range_maximum = range.maximum
        }
        // Version 2's fields, which an older DLL does not read.
        result.is_selected = info.isSelected
        if !info.customActions.isEmpty {
            result.action_names = UnsafePointer(strings(info.customActions))
            result.action_count = Int32(info.customActions.count)
        }
        result.stands_for_children = info.standsForChildren
        return value(result)
    }

    /// Representations of a clipboard or drag item. The data is copied.
    func dataItems(_ items: [DataItem]) -> UnsafeMutablePointer<WSUDataItem>? {
        array(items.map { item in
            let bytes = array([UInt8](item.data))
            return WSUDataItem(type: string(item.type), bytes: UnsafePointer(bytes), length: item.data.count)
        })
    }
}

/// Text runs as the bridge takes them: the joined text, and each run's
/// length in UTF-8 bytes of it, with its font from the cache.
@MainActor
struct BridgeText {
    let text: UnsafePointer<CChar>?
    let runs: UnsafeMutablePointer<WSUTextRun>?
    let count: Int32

    init(_ runs: [TextRun], arena: CallArena) {
        text = arena.string(runs.map(\.text).joined())
        self.runs = arena.array(zip(runs, Self.lengths(runs)).map { run, length in
            WSUTextRun(length: length, font: FontCache.font(run.font), color: WSUColor(run.color),
                       underline: run.isUnderlined, strikethrough: run.isStruckThrough, tracking: run.tracking)
        })
        count = Int32(runs.count)
    }

    /// Each run's length in UTF-8 bytes; together they are the joined text's.
    nonisolated static func lengths(_ runs: [TextRun]) -> [Int] {
        runs.map { $0.text.utf8.count }
    }
}
