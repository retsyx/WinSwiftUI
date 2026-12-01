import ShimSupport
import WSUPlatform

/// An input action such as a mouse click or a key press.
///
/// An event is a record: its properties are stored when it is created. The
/// platform layer creates events from native input; tests create them with the
/// class factory methods.
open class NSEvent: NSObject {
    // MARK: Types

    public enum EventType: UInt, Sendable {
        case leftMouseDown = 1
        case leftMouseUp = 2
        case rightMouseDown = 3
        case rightMouseUp = 4
        case mouseMoved = 5
        case leftMouseDragged = 6
        case rightMouseDragged = 7
        case mouseEntered = 8
        case mouseExited = 9
        case keyDown = 10
        case keyUp = 11
        case flagsChanged = 12
        case appKitDefined = 13
        case systemDefined = 14
        case applicationDefined = 15
        case periodic = 16
        case cursorUpdate = 17
        case rotate = 18
        case beginGesture = 19
        case endGesture = 20
        case scrollWheel = 22
        case tabletPoint = 23
        case tabletProximity = 24
        case otherMouseDown = 25
        case otherMouseUp = 26
        case otherMouseDragged = 27
        case gesture = 29
        case magnify = 30
        case swipe = 31
        case smartMagnify = 32
        case quickLook = 33
        case pressure = 34
        case directTouch = 37
        case changeMode = 38
    }

    public struct EventTypeMask: OptionSet, Sendable {
        public let rawValue: UInt64
        public init(rawValue: UInt64) { self.rawValue = rawValue }

        /// The mask that matches events of one type.
        public init(type: EventType) { self.rawValue = 1 << UInt64(type.rawValue) }

        public static let leftMouseDown = EventTypeMask(type: .leftMouseDown)
        public static let leftMouseUp = EventTypeMask(type: .leftMouseUp)
        public static let rightMouseDown = EventTypeMask(type: .rightMouseDown)
        public static let rightMouseUp = EventTypeMask(type: .rightMouseUp)
        public static let mouseMoved = EventTypeMask(type: .mouseMoved)
        public static let leftMouseDragged = EventTypeMask(type: .leftMouseDragged)
        public static let rightMouseDragged = EventTypeMask(type: .rightMouseDragged)
        public static let mouseEntered = EventTypeMask(type: .mouseEntered)
        public static let mouseExited = EventTypeMask(type: .mouseExited)
        public static let keyDown = EventTypeMask(type: .keyDown)
        public static let keyUp = EventTypeMask(type: .keyUp)
        public static let flagsChanged = EventTypeMask(type: .flagsChanged)
        public static let appKitDefined = EventTypeMask(type: .appKitDefined)
        public static let systemDefined = EventTypeMask(type: .systemDefined)
        public static let applicationDefined = EventTypeMask(type: .applicationDefined)
        public static let periodic = EventTypeMask(type: .periodic)
        public static let cursorUpdate = EventTypeMask(type: .cursorUpdate)
        public static let scrollWheel = EventTypeMask(type: .scrollWheel)
        public static let tabletPoint = EventTypeMask(type: .tabletPoint)
        public static let tabletProximity = EventTypeMask(type: .tabletProximity)
        public static let otherMouseDown = EventTypeMask(type: .otherMouseDown)
        public static let otherMouseUp = EventTypeMask(type: .otherMouseUp)
        public static let otherMouseDragged = EventTypeMask(type: .otherMouseDragged)
        public static let gesture = EventTypeMask(type: .gesture)
        public static let magnify = EventTypeMask(type: .magnify)
        public static let swipe = EventTypeMask(type: .swipe)
        public static let rotate = EventTypeMask(type: .rotate)
        public static let beginGesture = EventTypeMask(type: .beginGesture)
        public static let endGesture = EventTypeMask(type: .endGesture)
        public static let smartMagnify = EventTypeMask(type: .smartMagnify)
        public static let pressure = EventTypeMask(type: .pressure)
        public static let directTouch = EventTypeMask(type: .directTouch)
        public static let changeMode = EventTypeMask(type: .changeMode)
        public static let any = EventTypeMask(rawValue: UInt64.max)
    }

    public struct ModifierFlags: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }

        public static let capsLock = ModifierFlags(rawValue: 1 << 16)
        public static let shift = ModifierFlags(rawValue: 1 << 17)
        public static let control = ModifierFlags(rawValue: 1 << 18)
        public static let option = ModifierFlags(rawValue: 1 << 19)
        public static let command = ModifierFlags(rawValue: 1 << 20)
        public static let numericPad = ModifierFlags(rawValue: 1 << 21)
        public static let help = ModifierFlags(rawValue: 1 << 22)
        public static let function = ModifierFlags(rawValue: 1 << 23)
        public static let deviceIndependentFlagsMask = ModifierFlags(rawValue: 0xffff_0000)
    }

    /// The stage of a gesture or of scrolling.
    public struct Phase: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }

        public static let began = Phase(rawValue: 1 << 0)
        public static let stationary = Phase(rawValue: 1 << 1)
        public static let changed = Phase(rawValue: 1 << 2)
        public static let ended = Phase(rawValue: 1 << 3)
        public static let cancelled = Phase(rawValue: 1 << 4)
        public static let mayBegin = Phase(rawValue: 1 << 5)
    }

    // MARK: Stored record

    /// Everything an event carries. The platform layer fills one in.
    public struct _Record {
        public var type: EventType = .applicationDefined
        public var modifierFlags: ModifierFlags = []
        public var timestamp: TimeInterval = 0
        public var windowNumber: Int = 0
        public var locationInWindow: NSPoint = .zero
        public var eventNumber: Int = 0
        public var clickCount: Int = 0
        public var buttonNumber: Int = 0
        public var pressure: Float = 0
        public var characters: String?
        public var charactersIgnoringModifiers: String?
        public var isARepeat: Bool = false
        public var keyCode: UInt16 = 0
        public var deltaX: CGFloat = 0
        public var deltaY: CGFloat = 0
        public var deltaZ: CGFloat = 0
        public var scrollingDeltaX: CGFloat = 0
        public var scrollingDeltaY: CGFloat = 0
        public var hasPreciseScrollingDeltas: Bool = false
        public var isDirectionInvertedFromDevice: Bool = false
        public var phase: Phase = []
        public var momentumPhase: Phase = []
        public var magnification: CGFloat = 0
        public var rotation: Float = 0
        public var trackingNumber: Int = 0
        public var subtype: Int16 = 0
        public var data1: Int = 0
        public var data2: Int = 0
        /// The platform's key event a key event was made from; nil for an
        /// event an app made itself. What matches keyboard shortcuts by
        /// the key pressed, as the platform's menus do, reads it.
        public var platformKey: KeyEvent?
        /// The event was made from the platform's input: a press, release,
        /// move, wheel, pinch or key the platform reported, or what AppKit
        /// makes in answer to one (the drags of a held button, the release
        /// it sends when the platform cancels a press, the entries and exits
        /// of tracking areas). The platform has offered that input to its
        /// own elements first. False for an event an app made itself, with
        /// `NSEvent.mouseEvent(with:...)` and the like.
        public var isFromPlatform: Bool = false
        public init() {}
    }

    public var _record: _Record
    weak var _window: NSWindow?
    weak var _trackingArea: NSTrackingArea?

    public override init() {
        _record = _Record()
        super.init()
    }

    /// Creates an event from a filled-in record. For the platform layer.
    public init(_record record: _Record, window: NSWindow? = nil) {
        _record = record
        _window = window
        super.init()
    }

    // MARK: Properties

    open var type: EventType { _record.type }
    open var modifierFlags: ModifierFlags { _record.modifierFlags }
    open var timestamp: TimeInterval { _record.timestamp }
    open var windowNumber: Int { _record.windowNumber }
    open var locationInWindow: NSPoint { _record.locationInWindow }
    open var eventNumber: Int { _record.eventNumber }
    open var clickCount: Int { _record.clickCount }
    open var buttonNumber: Int { _record.buttonNumber }
    open var pressure: Float { _record.pressure }
    open var characters: String? { _record.characters }
    open var charactersIgnoringModifiers: String? { _record.charactersIgnoringModifiers }
    open var isARepeat: Bool { _record.isARepeat }
    open var keyCode: UInt16 { _record.keyCode }
    open var deltaX: CGFloat { _record.deltaX }
    open var deltaY: CGFloat { _record.deltaY }
    open var deltaZ: CGFloat { _record.deltaZ }
    open var scrollingDeltaX: CGFloat { _record.scrollingDeltaX }
    open var scrollingDeltaY: CGFloat { _record.scrollingDeltaY }
    open var hasPreciseScrollingDeltas: Bool { _record.hasPreciseScrollingDeltas }
    open var isDirectionInvertedFromDevice: Bool { _record.isDirectionInvertedFromDevice }
    open var phase: Phase { _record.phase }
    open var momentumPhase: Phase { _record.momentumPhase }
    open var magnification: CGFloat { _record.magnification }
    open var rotation: Float { _record.rotation }
    open var trackingNumber: Int { _record.trackingNumber }
    open var subtype: Int16 { _record.subtype }
    open var data1: Int { _record.data1 }
    open var data2: Int { _record.data2 }
    open var trackingArea: NSTrackingArea? { _trackingArea }

    /// Whether the event was made from the platform's input
    /// (`_Record.isFromPlatform`). SPI for the SwiftUI runtime: the
    /// platform has already offered such an event to SwiftUI's elements,
    /// so a hosting view delivers into its content only the events that
    /// did not come from the platform, such as those an app or a test
    /// sends through `NSApplication.sendEvent(_:)`.
    public var _isFromPlatform: Bool { _record.isFromPlatform }

    /// The window the event belongs to: the one it was made for, or, for
    /// an event made with a window number (`mouseEvent(with:...)`,
    /// `keyEvent(with:...)`), the application's window of that number.
    @preconcurrency @MainActor open var window: NSWindow? {
        if let _window { return _window }
        guard windowNumber > 0 else { return nil }
        return NSApplication.shared.window(withWindowNumber: windowNumber)
    }

    // MARK: Creating events

    open class func mouseEvent(
        with type: EventType, location: NSPoint, modifierFlags flags: ModifierFlags, timestamp time: TimeInterval,
        windowNumber wNum: Int, context unusedPassNil: NSGraphicsContext?, eventNumber eNum: Int,
        clickCount cNum: Int, pressure: Float
    ) -> NSEvent? {
        var record = _Record()
        record.type = type
        record.locationInWindow = location
        record.modifierFlags = flags
        record.timestamp = time
        record.windowNumber = wNum
        record.eventNumber = eNum
        record.clickCount = cNum
        record.pressure = pressure
        switch type {
        case .rightMouseDown, .rightMouseUp, .rightMouseDragged: record.buttonNumber = 1
        case .otherMouseDown, .otherMouseUp, .otherMouseDragged: record.buttonNumber = 2
        default: record.buttonNumber = 0
        }
        return NSEvent(_record: record)
    }

    open class func keyEvent(
        with type: EventType, location: NSPoint, modifierFlags flags: ModifierFlags, timestamp time: TimeInterval,
        windowNumber wNum: Int, context unusedPassNil: NSGraphicsContext?, characters keys: String,
        charactersIgnoringModifiers ukeys: String, isARepeat flag: Bool, keyCode code: UInt16
    ) -> NSEvent? {
        var record = _Record()
        record.type = type
        record.locationInWindow = location
        record.modifierFlags = flags
        record.timestamp = time
        record.windowNumber = wNum
        record.characters = keys
        record.charactersIgnoringModifiers = ukeys
        record.isARepeat = flag
        record.keyCode = code
        return NSEvent(_record: record)
    }

    open class func enterExitEvent(
        with type: EventType, location: NSPoint, modifierFlags flags: ModifierFlags, timestamp time: TimeInterval,
        windowNumber wNum: Int, context unusedPassNil: NSGraphicsContext?, eventNumber eNum: Int,
        trackingNumber tNum: Int, userData data: UnsafeMutableRawPointer?
    ) -> NSEvent? {
        var record = _Record()
        record.type = type
        record.locationInWindow = location
        record.modifierFlags = flags
        record.timestamp = time
        record.windowNumber = wNum
        record.eventNumber = eNum
        record.trackingNumber = tNum
        return NSEvent(_record: record)
    }

    open class func otherEvent(
        with type: EventType, location: NSPoint, modifierFlags flags: ModifierFlags, timestamp time: TimeInterval,
        windowNumber wNum: Int, context unusedPassNil: NSGraphicsContext?, subtype: Int16, data1 d1: Int, data2 d2: Int
    ) -> NSEvent? {
        var record = _Record()
        record.type = type
        record.locationInWindow = location
        record.modifierFlags = flags
        record.timestamp = time
        record.windowNumber = wNum
        record.subtype = subtype
        record.data1 = d1
        record.data2 = d2
        return NSEvent(_record: record)
    }

    // MARK: Current input state

    /// The modifier keys that are down now, whatever event is being handled.
    open class var modifierFlags: ModifierFlags {
        _onMain { _NSKey.modifierFlags(Platform.current.currentModifiers) }
    }

    /// The mouse buttons that are down now, one bit per button: the left
    /// button is bit 0, the right bit 1, the middle bit 2.
    open class var pressedMouseButtons: Int {
        let buttons = _onMain { Platform.current.currentPointerButtons }
        return (buttons.contains(.primary) ? 1 : 0) | (buttons.contains(.secondary) ? 2 : 0) | (buttons.contains(.middle) ? 4 : 0)
    }

    /// The pointer's position in screen coordinates.
    open class var mouseLocation: NSPoint {
        _onMain {
            let platform = Platform.current
            return _NSGeometry.appKitScreenPoint(platform.pointerLocation,
                                                 primary: _NSGeometry.primaryScreenFrame(platform.screens))
        }
    }

    open class var doubleClickInterval: TimeInterval { unimplemented() }
    open class var keyRepeatDelay: TimeInterval { unimplemented() }
    open class var keyRepeatInterval: TimeInterval { unimplemented() }

    // MARK: Monitors

    /// Installs a handler that sees the application's own events before they
    /// are dispatched, and may replace or swallow them.
    open class func addLocalMonitorForEvents(matching mask: EventTypeMask, handler block: @escaping (NSEvent) -> NSEvent?) -> Any? {
        let monitor = _EventMonitor(mask: mask, local: block)
        _EventMonitor.install(monitor)
        return monitor
    }

    /// Installs a handler that sees events sent to other applications.
    open class func addGlobalMonitorForEvents(matching mask: EventTypeMask, handler block: @escaping (NSEvent) -> Void) -> Any? {
        unimplemented()
    }

    open class func removeMonitor(_ eventMonitor: Any) {
        guard let monitor = eventMonitor as? _EventMonitor else { return }
        _EventMonitor.remove(monitor)
    }

    /// Runs `event` through the local monitors, oldest first. Returns the event
    /// to dispatch, or nil when a monitor swallowed it. `NSApplication.sendEvent`
    /// calls this.
    public static func _applyLocalMonitors(to event: NSEvent) -> NSEvent? {
        var current = event
        for monitor in _EventMonitor.snapshot() where monitor.mask.contains(EventTypeMask(type: current.type)) {
            guard let next = monitor.local(current) else { return nil }
            current = next
        }
        return current
    }
}

/// One installed local event monitor.
final class _EventMonitor {
    let mask: NSEvent.EventTypeMask
    let local: (NSEvent) -> NSEvent?

    init(mask: NSEvent.EventTypeMask, local: @escaping (NSEvent) -> NSEvent?) {
        self.mask = mask
        self.local = local
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var installed: [_EventMonitor] = []

    static func install(_ monitor: _EventMonitor) {
        lock.lock(); defer { lock.unlock() }
        installed.append(monitor)
    }

    static func remove(_ monitor: _EventMonitor) {
        lock.lock(); defer { lock.unlock() }
        installed.removeAll { $0 === monitor }
    }

    static func snapshot() -> [_EventMonitor] {
        lock.lock(); defer { lock.unlock() }
        return installed
    }
}
