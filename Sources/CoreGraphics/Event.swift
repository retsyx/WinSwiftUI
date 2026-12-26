// CGEvent: Quartz Event Services. An event here is a record in memory; reading
// the state of the input devices and delivering an event to the system both
// need the platform, and trap, but for the pointer's position, which a new
// event takes.

import ShimSupport
import WinSDK

/// The kind of a low-level input event.
public enum CGEventType: UInt32, Sendable {
    case null = 0
    case leftMouseDown = 1
    case leftMouseUp = 2
    case rightMouseDown = 3
    case rightMouseUp = 4
    case mouseMoved = 5
    case leftMouseDragged = 6
    case rightMouseDragged = 7
    case keyDown = 10
    case keyUp = 11
    case flagsChanged = 12
    case scrollWheel = 22
    case tabletPointer = 23
    case tabletProximity = 24
    case otherMouseDown = 25
    case otherMouseUp = 26
    case otherMouseDragged = 27
    case tapDisabledByTimeout = 0xFFFF_FFFE
    case tapDisabledByUserInput = 0xFFFF_FFFF
}

/// The modifier keys and other state that accompany an event.
public struct CGEventFlags: OptionSet, Hashable, Sendable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }

    public static let maskAlphaShift = CGEventFlags(rawValue: 0x0001_0000)
    public static let maskShift = CGEventFlags(rawValue: 0x0002_0000)
    public static let maskControl = CGEventFlags(rawValue: 0x0004_0000)
    public static let maskAlternate = CGEventFlags(rawValue: 0x0008_0000)
    public static let maskCommand = CGEventFlags(rawValue: 0x0010_0000)
    public static let maskNumericPad = CGEventFlags(rawValue: 0x0020_0000)
    public static let maskHelp = CGEventFlags(rawValue: 0x0040_0000)
    public static let maskSecondaryFn = CGEventFlags(rawValue: 0x0080_0000)
    public static let maskNonCoalesced = CGEventFlags(rawValue: 0x0000_0100)
}

/// The unit of a scroll-wheel event's deltas.
public enum CGScrollEventUnit: UInt32, Sendable {
    case pixel = 0
    case line = 1
}

/// Where in the system's event stream an event is inserted.
public enum CGEventTapLocation: UInt32, Sendable {
    case cghidEventTap = 0
    case cgSessionEventTap = 1
    case cgAnnotatedSessionEventTap = 2
}

/// Which table of input-device state an event source reads and updates.
public enum CGEventSourceStateID: Int32, Sendable {
    case privateState = -1
    case combinedSessionState = 0
    case hidSystemState = 1
}

/// A numbered value carried by an event.
public enum CGEventField: UInt32, Sendable {
    case mouseEventNumber = 0
    case mouseEventClickState = 1
    case mouseEventPressure = 2
    case mouseEventButtonNumber = 3
    case mouseEventDeltaX = 4
    case mouseEventDeltaY = 5
    case mouseEventInstantMouser = 6
    case mouseEventSubtype = 7
    case keyboardEventAutorepeat = 8
    case keyboardEventKeycode = 9
    case keyboardEventKeyboardType = 10
    /// The scroll along an axis in lines, as an integer. Axis 1 is vertical.
    case scrollWheelEventDeltaAxis1 = 11
    case scrollWheelEventDeltaAxis2 = 12
    case scrollWheelEventDeltaAxis3 = 13
    case scrollWheelEventInstantMouser = 14
    /// Whether the deltas are in pixels, as a continuous device produces them.
    case scrollWheelEventIsContinuous = 88
    /// The scroll along an axis in lines, with a fraction.
    case scrollWheelEventFixedPtDeltaAxis1 = 93
    case scrollWheelEventFixedPtDeltaAxis2 = 94
    case scrollWheelEventFixedPtDeltaAxis3 = 95
    /// The scroll along an axis in pixels.
    case scrollWheelEventPointDeltaAxis1 = 96
    case scrollWheelEventPointDeltaAxis2 = 97
    case scrollWheelEventPointDeltaAxis3 = 98
    case scrollWheelEventScrollPhase = 99
    case scrollWheelEventScrollCount = 100
    case scrollWheelEventMomentumPhase = 123
}

/// Time since system startup, in nanoseconds.
public typealias CGEventTimestamp = UInt64

/// The state that new events are created against.
public final class CGEventSource: @unchecked Sendable {
    public let stateID: CGEventSourceStateID

    public init?(stateID: CGEventSourceStateID) {
        self.stateID = stateID
    }

    /// The number of pixels that one line of scrolling stands for.
    public var pixelsPerLine: Double = 10
}

/// A low-level input event.
public final class CGEvent: @unchecked Sendable {
    /// Pixels in a line of scrolling when an event has no source to say.
    private static let defaultPixelsPerLine: Double = 10

    private var integerFields: [CGEventField: Int64] = [:]
    private var doubleFields: [CGEventField: Double] = [:]
    private var storedLocation: CGPoint

    public var type: CGEventType
    public var flags: CGEventFlags = []
    public var timestamp: CGEventTimestamp = 0

    private init(type: CGEventType) {
        self.type = type
        storedLocation = CGEvent._currentPointerLocation()
    }

    /// An event of the null type, to be given a type and fields.
    public convenience init?(source: CGEventSource?) {
        self.init(type: .null)
    }

    /// A scroll-wheel event. `wheel1` scrolls vertically, `wheel2`
    /// horizontally; `wheelCount` says how many of the three are meant.
    public convenience init?(scrollWheelEvent2Source source: CGEventSource?, units: CGScrollEventUnit,
                             wheelCount: UInt32, wheel1: Int32, wheel2: Int32, wheel3: Int32) {
        guard (1...3).contains(wheelCount) else { return nil }
        self.init(type: .scrollWheel)
        let pixelsPerLine = source?.pixelsPerLine ?? CGEvent.defaultPixelsPerLine
        let wheels = [wheel1, wheel2, wheel3]
        let lineFields: [CGEventField] = [.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2, .scrollWheelEventDeltaAxis3]
        let fixedFields: [CGEventField] = [.scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2,
                                           .scrollWheelEventFixedPtDeltaAxis3]
        let pointFields: [CGEventField] = [.scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2,
                                           .scrollWheelEventPointDeltaAxis3]
        for axis in 0..<Int(wheelCount) {
            let value = Double(wheels[axis])
            let lines = units == .pixel ? value / pixelsPerLine : value
            let points = units == .pixel ? value : value * pixelsPerLine
            integerFields[lineFields[axis]] = Int64(lines.rounded(.towardZero))
            doubleFields[fixedFields[axis]] = lines
            integerFields[pointFields[axis]] = Int64(points.rounded(.towardZero))
        }
        integerFields[.scrollWheelEventIsContinuous] = units == .pixel ? 1 : 0
    }

    /// The pointer's position for the event, in the global coordinates whose
    /// origin is the top-left corner of the main display. A new event takes
    /// the pointer's current position.
    public var location: CGPoint {
        get { storedLocation }
        set { storedLocation = newValue }
    }

    /// Where the pointer is now, in the coordinates of `location`, as the
    /// platform in use has it. WSUPlatform sets this when a platform is
    /// installed; it answers on the main thread and gives nil elsewhere.
    package nonisolated(unsafe) static var _platformPointerLocation: (@Sendable () -> CGPoint?)?

    /// The pointer's position now: the platform's, or else the system's
    /// cursor in points at the system's scale.
    static func _currentPointerLocation() -> CGPoint {
        if let location = _platformPointerLocation?() { return location }
        var point = POINT()
        guard GetCursorPos(&point) else { return .zero }
        let scale = Double(GetDpiForSystem()) / 96
        return CGPoint(x: Double(point.x) / scale, y: Double(point.y) / scale)
    }

    /// `location` in the coordinates whose origin is the bottom-left corner
    /// of the main display.
    public var unflippedLocation: CGPoint { unimplemented() }

    public func getIntegerValueField(_ field: CGEventField) -> Int64 {
        integerFields[field] ?? doubleFields[field].map { Int64($0.rounded(.towardZero)) } ?? 0
    }

    public func setIntegerValueField(_ field: CGEventField, value: Int64) {
        doubleFields[field] = nil
        integerFields[field] = value
    }

    public func getDoubleValueField(_ field: CGEventField) -> Double {
        doubleFields[field] ?? integerFields[field].map(Double.init) ?? 0
    }

    public func setDoubleValueField(_ field: CGEventField, value: Double) {
        integerFields[field] = nil
        doubleFields[field] = value
    }

    /// A separate event with the same contents.
    public func copy() -> CGEvent? {
        let copy = CGEvent(type: type)
        copy.flags = flags
        copy.timestamp = timestamp
        copy.integerFields = integerFields
        copy.doubleFields = doubleFields
        copy.storedLocation = storedLocation
        return copy
    }

    /// Inserts the event into the system's event stream, as though the user
    /// had produced it.
    public func post(tap: CGEventTapLocation) { unimplemented() }
}
